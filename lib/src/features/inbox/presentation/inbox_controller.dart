import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mattermost_flutter/src/core/async/operation_status.dart';
import 'package:mattermost_flutter/src/core/async/request_cancellation.dart';
import 'package:mattermost_flutter/src/domain/models/auth_session.dart';
import 'package:mattermost_flutter/src/domain/models/channel.dart';
import 'package:mattermost_flutter/src/domain/models/post.dart';
import 'package:mattermost_flutter/src/features/inbox/domain/models/inbox_candidate.dart';
import 'package:mattermost_flutter/src/features/inbox/domain/models/inbox_counters.dart';
import 'package:mattermost_flutter/src/features/inbox/domain/models/inbox_item.dart';
import 'package:mattermost_flutter/src/features/inbox/domain/models/inbox_realtime_event.dart';
import 'package:mattermost_flutter/src/features/inbox/domain/models/postponed_reference.dart';
import 'package:mattermost_flutter/src/features/inbox/domain/policies/apply_inbox_post_change.dart';
import 'package:mattermost_flutter/src/features/inbox/domain/repositories/inbox_repository.dart';
import 'package:mattermost_flutter/src/features/inbox/domain/repositories/postponed_repository.dart';

/// One foreground-only notification produced by a newly received Inbox post.
final class InboxInAppNotification {
  const InboxInAppNotification({required this.candidate});

  final InboxPostCandidate candidate;

  String get id => candidate.post.id;
}

final class InboxViewState {
  InboxViewState({
    required InboxSnapshot snapshot,
    List<InboxItem> pendingReads = const <InboxItem>[],
    this.readFailureCount = 0,
    this.threadReadsAwaitingRefresh = const <String>{},
    this.counters = InboxCounters.empty,
    this.hasLoadedSnapshot = false,
    this.initialLoadStatus = const OperationStatus.idle(),
    this.refreshStatus = const OperationStatus.idle(),
    this.connectionStatus = InboxConnectionStatus.disconnected,
    this.inAppNotification,
  }) : _sourceSnapshot = snapshot,
       _pendingReads = pendingReads,
       snapshot = _withoutReadItems(snapshot, pendingReads);

  final InboxSnapshot _sourceSnapshot;
  final List<InboxItem> _pendingReads;
  final int readFailureCount;
  final Set<String> threadReadsAwaitingRefresh;

  bool isThreadReadPending(String id) =>
      threadReadsAwaitingRefresh.contains(id) ||
      _pendingReads.whereType<ThreadInboxItem>().any(
        (ThreadInboxItem item) => item.thread.id == id,
      );

  final InboxSnapshot snapshot;
  final InboxCounters counters;
  final bool hasLoadedSnapshot;
  final OperationStatus initialLoadStatus;
  final OperationStatus refreshStatus;
  final InboxConnectionStatus connectionStatus;
  final InboxInAppNotification? inAppNotification;

  int get newMessageCount =>
      hasLoadedSnapshot ? snapshot.newMessageCount : counters.newMessages;

  int get postponedMessageCount => hasLoadedSnapshot
      ? snapshot.postponedMessageCount
      : counters.postponedMessages;

  bool get hasNewItems => newMessageCount > 0;

  InboxViewState copyWith({
    InboxSnapshot? snapshot,
    List<InboxItem>? pendingReads,
    int? readFailureCount,
    Set<String>? threadReadsAwaitingRefresh,
    InboxCounters? counters,
    bool? hasLoadedSnapshot,
    OperationStatus? initialLoadStatus,
    OperationStatus? refreshStatus,
    InboxConnectionStatus? connectionStatus,
    InboxInAppNotification? inAppNotification,
  }) => InboxViewState(
    snapshot: snapshot ?? _sourceSnapshot,
    pendingReads: pendingReads ?? _pendingReads,
    readFailureCount: readFailureCount ?? this.readFailureCount,
    threadReadsAwaitingRefresh:
        threadReadsAwaitingRefresh ?? this.threadReadsAwaitingRefresh,
    counters: counters ?? this.counters,
    hasLoadedSnapshot: hasLoadedSnapshot ?? this.hasLoadedSnapshot,
    initialLoadStatus: initialLoadStatus ?? this.initialLoadStatus,
    refreshStatus: refreshStatus ?? this.refreshStatus,
    connectionStatus: connectionStatus ?? this.connectionStatus,
    inAppNotification: inAppNotification ?? this.inAppNotification,
  );
}

final class InboxController extends AsyncNotifier<InboxViewState> {
  InboxController(
    this._sessionProvider,
    this._inboxProvider,
    this._postponedProvider,
  );

  final Provider<AuthSession?> _sessionProvider;
  final Provider<InboxRepository> _inboxProvider;
  final Provider<PostponedRepository> _postponedProvider;
  RequestCancellation? _cancellation;
  AuthSession? _session;
  InboxRepository? _inbox;
  PostponedRepository? _postponed;
  StreamSubscription<InboxRealtimeEvent>? _realtimeSubscription;
  final List<InboxPostChanged> _pendingRealtimePostChanges =
      <InboxPostChanged>[];
  final Set<String> _individuallyViewedPostIds = <String>{};
  final List<({InboxItem item, Completer<bool> result})> _pendingReads = [];
  _InboxOperation _operation = _InboxOperation.idle;
  bool _realtimeRefreshQueued = false;
  var _buildGeneration = 0;
  Future<void> _counterWrite = Future<void>.value();

  @override
  Future<InboxViewState> build() async {
    final int generation = ++_buildGeneration;
    _cancellation?.cancel();
    final RequestCancellation cancellation = RequestCancellation();
    _cancellation = cancellation;
    unawaited(_realtimeSubscription?.cancel());
    _realtimeSubscription = null;
    _pendingRealtimePostChanges.clear();
    _individuallyViewedPostIds.clear();
    _operation = _InboxOperation.idle;
    _realtimeRefreshQueued = false;
    ref.onDispose(() {
      cancellation.cancel();
      if (generation == _buildGeneration) {
        _buildGeneration += 1;
        for (final request in _pendingReads) {
          request.result.complete(false);
        }
        _pendingReads.clear();
        unawaited(_realtimeSubscription?.cancel());
      }
    });
    final AuthSession? session = ref.watch(_sessionProvider);
    _session = session;
    if (session == null) {
      _inbox = null;
      _postponed = null;
      return InboxViewState(snapshot: InboxSnapshot(), hasLoadedSnapshot: true);
    }
    final InboxRepository inbox = ref.watch(_inboxProvider);
    final PostponedRepository postponed = ref.watch(_postponedProvider);
    _inbox = inbox;
    _postponed = postponed;
    InboxCounters counters = InboxCounters.empty;
    try {
      counters = await cancellation.run(
        () => inbox.loadCounters(session: session),
      );
    } on Object {
      if (cancellation.isCancelled) rethrow;
      // A corrupt or unavailable local count must not block the authoritative
      // Inbox request. Zero is the safe fallback until that request completes.
    }
    final InboxViewState result = InboxViewState(
      snapshot: InboxSnapshot(),
      counters: counters,
      initialLoadStatus: const OperationStatus.inProgress(),
    );
    unawaited(
      _loadInitialAfterBuild(
        session: session,
        inbox: inbox,
        generation: generation,
      ),
    );
    return result;
  }

  Future<void> _loadInitialAfterBuild({
    required AuthSession session,
    required InboxRepository inbox,
    required int generation,
  }) async {
    await Future<void>.delayed(Duration.zero);
    if (_cancellation?.isCancelled != false || generation != _buildGeneration) {
      return;
    }
    await _loadInitial(session: session, inbox: inbox, generation: generation);
  }

  Future<void> retryInitialLoad() async {
    final AuthSession? session = _session;
    final InboxRepository? inbox = _inbox;
    if (session == null || inbox == null) return;
    await _loadInitial(
      session: session,
      inbox: inbox,
      generation: _buildGeneration,
    );
  }

  Future<void> _loadInitial({
    required AuthSession session,
    required InboxRepository inbox,
    required int generation,
  }) async {
    final InboxViewState? current = state.value;
    if (_operation != _InboxOperation.idle ||
        current == null ||
        current.hasLoadedSnapshot ||
        generation != _buildGeneration) {
      return;
    }
    _operation = _InboxOperation.initialLoad;
    state = AsyncData(
      current.copyWith(initialLoadStatus: const OperationStatus.inProgress()),
    );
    try {
      final RequestCancellation? cancellation = _cancellation;
      if (cancellation == null) return;
      final InboxSnapshot snapshot = await cancellation.run(
        () => inbox.load(session: session),
      );
      if (generation != _buildGeneration) return;
      final InboxCounters counters = _countersFor(snapshot);
      final InboxViewState latest = state.value ?? current;
      state = AsyncData(
        latest.copyWith(
          snapshot: snapshot,
          counters: counters,
          hasLoadedSnapshot: true,
          initialLoadStatus: const OperationStatus.idle(),
        ),
      );
      _persistCounters(counters);
      _listenRealtime(session: session, inbox: inbox, generation: generation);
    } on Object catch (error) {
      if (_cancellation?.isCancelled == false &&
          generation == _buildGeneration) {
        final InboxViewState latest = state.value ?? current;
        state = AsyncData(
          latest.copyWith(initialLoadStatus: OperationStatus.failed(error)),
        );
      }
    } finally {
      if (generation == _buildGeneration) _finishBusyOperation();
    }
  }

  void _listenRealtime({
    required AuthSession session,
    required InboxRepository inbox,
    required int generation,
  }) {
    _realtimeSubscription = inbox
        .watch(session: session)
        .listen(
          (InboxRealtimeEvent event) {
            if (generation == _buildGeneration) _onRealtimeEvent(event);
          },
          onError: (Object error, StackTrace stackTrace) {
            if (generation == _buildGeneration) {
              _setConnectionStatus(InboxConnectionStatus.disconnected);
            }
          },
          onDone: () {
            if (generation == _buildGeneration) {
              _setConnectionStatus(InboxConnectionStatus.disconnected);
            }
          },
        );
  }

  /// Replaces a potentially half-open socket and reconciles events missed
  /// while the process was suspended.
  void handleAppResumed() {
    final InboxRepository? inbox = _inbox;
    if (_session == null || inbox == null) return;
    _setConnectionStatus(InboxConnectionStatus.connecting);
    inbox.reconnectRealtime();
    _realtimeRefreshQueued = true;
    unawaited(_refreshFromRealtime());
  }

  void _onRealtimeEvent(InboxRealtimeEvent event) {
    final InboxViewState? current = state.value;
    if (current == null) return;
    switch (event) {
      case InboxConnectionChanged(:final status):
        _setConnectionStatus(status);
      case InboxPostChanged():
        if (_operation != _InboxOperation.idle) {
          _pendingRealtimePostChanges.add(event);
          return;
        }
        _applyRealtimePostChange(current, event);
      case InboxRefreshRequired():
        _realtimeRefreshQueued = true;
        unawaited(_refreshFromRealtime());
    }
  }

  void _applyRealtimePostChange(
    InboxViewState current,
    InboxPostChanged change,
  ) {
    final InboxPostCandidate? effectiveCandidate =
        _individuallyViewedPostIds.contains(change.postId)
        ? null
        : change.candidate;
    final bool wasAlreadyPresent = current._sourceSnapshot.newItems.any(
      (InboxItem item) => item.postIds.contains(change.postId),
    );
    final InboxSnapshot snapshot = applyInboxPostChange(
      snapshot: current._sourceSnapshot,
      postId: change.postId,
      candidate: effectiveCandidate,
    );
    final bool wasAdded =
        !wasAlreadyPresent &&
        effectiveCandidate != null &&
        _withoutReadItems(snapshot, current._pendingReads).newItems.any(
          (InboxItem item) => item.postIds.contains(change.postId),
        );
    final InboxCounters counters = _countersFor(snapshot);
    state = AsyncData(
      current.copyWith(
        snapshot: snapshot,
        counters: counters,
        inAppNotification: wasAdded
            ? InboxInAppNotification(candidate: effectiveCandidate)
            : current.inAppNotification,
      ),
    );
    _persistCounters(counters);
  }

  void _setConnectionStatus(InboxConnectionStatus status) {
    final InboxViewState? current = state.value;
    if (current == null || current.connectionStatus == status) return;
    state = AsyncData(current.copyWith(connectionStatus: status));
  }

  Future<void> _refreshFromRealtime() async {
    if (_operation != _InboxOperation.idle || !_realtimeRefreshQueued) return;
    _realtimeRefreshQueued = false;
    await refresh();
  }

  Future<void> refresh() async {
    final InboxViewState? current = state.value;
    final AuthSession? session = _session;
    final InboxRepository? inbox = _inbox;
    if (_operation != _InboxOperation.idle ||
        current == null ||
        session == null ||
        inbox == null) {
      return;
    }
    if (!current.hasLoadedSnapshot) {
      await retryInitialLoad();
      return;
    }
    final int generation = _buildGeneration;
    _operation = _InboxOperation.refresh;
    state = AsyncData(
      current.copyWith(refreshStatus: const OperationStatus.inProgress()),
    );
    try {
      final RequestCancellation? cancellation = _cancellation;
      if (cancellation == null) return;
      final InboxSnapshot snapshot = await cancellation.run(
        () => inbox.load(session: session),
      );
      if (generation != _buildGeneration) return;
      final InboxViewState latest = state.value ?? current;
      final InboxCounters counters = _countersFor(snapshot);
      state = AsyncData(
        latest.copyWith(
          snapshot: snapshot,
          counters: counters,
          refreshStatus: const OperationStatus.idle(),
          threadReadsAwaitingRefresh: const <String>{},
        ),
      );
      _persistCounters(counters);
    } on Object catch (error) {
      if (generation == _buildGeneration &&
          _cancellation?.isCancelled == false) {
        final InboxViewState latest = state.value ?? current;
        state = AsyncData(
          latest.copyWith(refreshStatus: OperationStatus.failed(error)),
        );
      }
    } finally {
      if (generation == _buildGeneration) _finishBusyOperation();
    }
  }

  Future<bool> postpone(InboxItem item) =>
      _move(_latestDirectMessage(item), toPostponed: true);
  Future<bool> remove(InboxItem item) => _move(item, toPostponed: false);

  /// Adds the selected message to Postponed even when it is not in New.
  Future<bool> postponeMessage({
    required Post post,
    required SidebarChannel channel,
  }) async {
    final AuthSession? session = _session;
    final PostponedRepository? postponed = _postponed;
    if (session == null ||
        postponed == null ||
        post.id.isEmpty ||
        post.isDeleted ||
        _operation == _InboxOperation.move) {
      return false;
    }
    final bool ownsOperation = _operation == _InboxOperation.idle;
    if (ownsOperation) _operation = _InboxOperation.move;
    final int generation = _buildGeneration;
    final DateTime now = DateTime.now().toUtc();
    try {
      await postponed.save(
        session: session,
        references: <PostponedReference>[
          PostponedReference(
            postId: post.id,
            kind: PostponedReferenceKind.post,
            addedAt: now,
          ),
        ],
      );
      if (generation != _buildGeneration || _session != session) return true;
      final InboxViewState? current = state.value;
      if (ownsOperation && current != null && current.hasLoadedSnapshot) {
        final ChannelPostInboxItem item = ChannelPostInboxItem(
          candidate: InboxPostCandidate(
            post: post,
            channel: channel,
            reason: InboxAttentionReason.allMessagesSubscription,
          ),
          postponedAt: now,
        );
        final List<InboxItem> newItems = List<InboxItem>.of(
          current._sourceSnapshot.newItems,
        );
        final List<InboxItem> postponedItems = List<InboxItem>.of(
          current._sourceSnapshot.postponedItems,
        );
        _removePostIds(newItems, item);
        _removePostIds(postponedItems, item);
        postponedItems.add(item);
        final InboxSnapshot snapshot = InboxSnapshot(
          newItems: newItems,
          postponedItems: postponedItems,
          builtAt: current._sourceSnapshot.builtAt,
          hasIncompleteMentionReconstruction:
              current._sourceSnapshot.hasIncompleteMentionReconstruction,
        );
        final InboxCounters counters = _countersFor(snapshot);
        state = AsyncData(
          current.copyWith(snapshot: snapshot, counters: counters),
        );
        _persistCounters(counters);
      } else {
        _realtimeRefreshQueued = true;
      }
      return true;
    } on Object {
      return false;
    } finally {
      if (ownsOperation && generation == _buildGeneration) {
        _finishBusyOperation();
      }
    }
  }

  InboxItem _latestDirectMessage(InboxItem item) => switch (item) {
    DirectMessageBundleInboxItem(messages: final messages) =>
      DirectMessageBundleInboxItem(
        channelId: item.channelId,
        authorId: item.authorId,
        automationClass: item.automationClass,
        messages: <InboxPostCandidate>[messages.last],
      ),
    _ => item,
  };

  /// Removes an unfollowed CRT thread from both volatile Inbox queues.
  void removeUnfollowedThread(String rootPostId) {
    final InboxViewState? current = state.value;
    if (current == null) return;
    final InboxSnapshot snapshot = _snapshotWithoutThread(
      current._sourceSnapshot,
      rootPostId,
    );
    final InboxCounters counters = _countersFor(snapshot);
    state = AsyncData(current.copyWith(snapshot: snapshot, counters: counters));
    _persistCounters(counters);
  }

  InboxSnapshot _snapshotWithoutThread(
    InboxSnapshot current,
    String rootPostId,
  ) {
    List<InboxItem> withoutThread(Iterable<InboxItem> items) => items
        .where(
          (InboxItem item) =>
              item is! ThreadInboxItem || item.thread.id != rootPostId,
        )
        .toList(growable: false);
    return InboxSnapshot(
      newItems: withoutThread(current.newItems),
      postponedItems: withoutThread(current.postponedItems),
      builtAt: current.builtAt,
      hasIncompleteMentionReconstruction:
          current.hasIncompleteMentionReconstruction,
    );
  }

  Future<bool> markRead(InboxItem item) {
    final InboxViewState? current = state.value;
    if (current == null || !current.hasLoadedSnapshot || _session == null) {
      return Future<bool>.value(false);
    }
    final Completer<bool> result = Completer<bool>();
    _pendingReads.add((item: item, result: result));
    state = AsyncData(current.copyWith(pendingReads: _pendingReadItems));
    if (_operation == _InboxOperation.idle) unawaited(_drainReads());
    return result.future;
  }

  List<InboxItem> get _pendingReadItems =>
      _pendingReads.map((request) => request.item).toList(growable: false);

  Future<void> _drainReads() async {
    final AuthSession? session = _session;
    final InboxRepository? inbox = _inbox;
    final RequestCancellation? cancellation = _cancellation;
    if (session == null || inbox == null || cancellation == null) return;
    final int generation = _buildGeneration;
    _operation = _InboxOperation.markRead;
    try {
      while (_pendingReads.isNotEmpty) {
        final request = _pendingReads.first;
        final InboxItem item = request.item;
        var succeeded = false;
        try {
          await cancellation.run(
            () => inbox.markRead(session: session, item: item),
          );
          succeeded = true;
        } on Object {
          // The source snapshot remains available to restore unread content.
        }
        if (generation != _buildGeneration) return;
        _pendingReads.removeAt(0);
        final InboxViewState current = state.requireValue;
        final InboxSnapshot snapshot = succeeded
            ? _withoutReadItems(current._sourceSnapshot, <InboxItem>[item])
            : current._sourceSnapshot;
        if (succeeded) {
          _individuallyViewedPostIds.addAll(item.postIds);
          if (item is DirectMessageBundleInboxItem) {
            // Suppress queued edits for every bundle cleared by this dialog
            // read, including bundles from other senders.
            _individuallyViewedPostIds.addAll(
              current._sourceSnapshot.newItems
                  .whereType<DirectMessageBundleInboxItem>()
                  .where(
                    (DirectMessageBundleInboxItem bundle) =>
                        bundle.channelId == item.channelId,
                  )
                  .expand(
                    (DirectMessageBundleInboxItem bundle) => bundle.postIds,
                  ),
            );
          }
        }
        if (item is ThreadInboxItem ||
            (succeeded && item is DirectMessageBundleInboxItem)) {
          _realtimeRefreshQueued = true;
        }
        final InboxCounters counters = _countersFor(snapshot);
        state = AsyncData(
          current.copyWith(
            snapshot: snapshot,
            pendingReads: _pendingReadItems,
            threadReadsAwaitingRefresh: succeeded && item is ThreadInboxItem
                ? <String>{
                    ...current.threadReadsAwaitingRefresh,
                    item.thread.id,
                  }
                : current.threadReadsAwaitingRefresh,
            counters: counters,
            readFailureCount: current.readFailureCount + (succeeded ? 0 : 1),
          ),
        );
        if (succeeded) _persistCounters(counters);
        request.result.complete(succeeded);
      }
    } finally {
      if (generation == _buildGeneration) _finishBusyOperation();
    }
  }

  Future<bool> _move(InboxItem item, {required bool toPostponed}) async {
    final InboxViewState? current = state.value;
    final AuthSession? session = _session;
    final PostponedRepository? postponed = _postponed;
    if (_operation != _InboxOperation.idle ||
        current == null ||
        session == null ||
        postponed == null) {
      return false;
    }
    _operation = _InboxOperation.move;
    final DateTime now = DateTime.now().toUtc();
    final PostponedReferenceKind kind = item is ThreadInboxItem
        ? PostponedReferenceKind.thread
        : PostponedReferenceKind.post;
    final List<PostponedReference> references = item.postIds
        .map(
          (String id) =>
              PostponedReference(postId: id, kind: kind, addedAt: now),
        )
        .toList(growable: false);
    try {
      if (toPostponed) {
        await postponed.save(session: session, references: references);
        // TODO(inbox): postponing a CRT thread must also mark it read and
        // unfollow it with retry/backoff after the preference is durable.
      } else {
        await postponed.remove(session: session, references: references);
      }
      final List<InboxItem> newItems = List<InboxItem>.of(
        current._sourceSnapshot.newItems,
      );
      final List<InboxItem> postponedItems = List<InboxItem>.of(
        current._sourceSnapshot.postponedItems,
      );
      if (toPostponed) {
        _removePostIds(newItems, item);
        postponedItems.add(_withPostponedAt(item, now));
      } else {
        _removePostIds(postponedItems, item);
      }
      final InboxSnapshot snapshot = InboxSnapshot(
        newItems: newItems,
        postponedItems: postponedItems,
        builtAt: current._sourceSnapshot.builtAt,
        hasIncompleteMentionReconstruction:
            current._sourceSnapshot.hasIncompleteMentionReconstruction,
      );
      final InboxCounters counters = _countersFor(snapshot);
      final InboxViewState latest = state.value ?? current;
      state = AsyncData(
        latest.copyWith(
          snapshot: snapshot,
          counters: counters,
          refreshStatus: const OperationStatus.idle(),
        ),
      );
      _persistCounters(counters);
      return true;
    } on Object {
      return false;
    } finally {
      _finishBusyOperation();
    }
  }

  void _finishBusyOperation() {
    _operation = _InboxOperation.idle;
    final InboxViewState? current = state.value;
    if (current != null && _pendingRealtimePostChanges.isNotEmpty) {
      for (final InboxPostChanged change in _pendingRealtimePostChanges) {
        final InboxViewState? latest = state.value;
        if (latest != null) _applyRealtimePostChange(latest, change);
      }
      _pendingRealtimePostChanges.clear();
    }
    if (_pendingReads.isNotEmpty) {
      unawaited(_drainReads());
    } else if (_realtimeRefreshQueued) {
      unawaited(_refreshFromRealtime());
    }
  }

  void _removePostIds(List<InboxItem> items, InboxItem removed) {
    final Set<String> removedIds = removed.postIds.toSet();
    for (var index = items.length - 1; index >= 0; index--) {
      final InboxItem current = items[index];
      if (current is DirectMessageBundleInboxItem) {
        final Set<String> retainedIds = current.postIds.toSet()
          ..removeAll(removedIds);
        if (retainedIds.length == current.postIds.length) continue;
        if (retainedIds.isEmpty) {
          items.removeAt(index);
        } else {
          items[index] = current.retainingPostIds(retainedIds);
        }
      } else if (current.postIds.any(removedIds.contains)) {
        items.removeAt(index);
      }
    }
  }

  InboxItem _withPostponedAt(InboxItem item, DateTime at) => switch (item) {
    ThreadInboxItem() => ThreadInboxItem(
      thread: item.thread,
      latestReplies: item.latestReplies,
      channel: item.channel,
      teamId: item.teamId,
      rootAttentionReason: item.rootAttentionReason,
      unreadMentionDetails: item.unreadMentionDetails,
      reactivatesPostponed: item.reactivatesPostponed,
      postponedAt: at,
    ),
    ChannelPostInboxItem() => ChannelPostInboxItem(
      candidate: item.candidate,
      postponedAt: at,
    ),
    DirectMessageBundleInboxItem() => DirectMessageBundleInboxItem(
      channelId: item.channelId,
      authorId: item.authorId,
      automationClass: item.automationClass,
      messages: item.messages,
      postponedAt: at,
    ),
  };

  InboxCounters _countersFor(InboxSnapshot snapshot) => InboxCounters(
    newMessages: snapshot.newMessageCount,
    postponedMessages: snapshot.postponedMessageCount,
  );

  void _persistCounters(InboxCounters counters) {
    final AuthSession? session = _session;
    final InboxRepository? inbox = _inbox;
    if (session == null || inbox == null) return;
    _counterWrite = _counterWrite.then((_) async {
      try {
        await inbox.saveCounters(session: session, counters: counters);
      } on Object {
        // Counts are a startup hint. The live in-memory snapshot remains the
        // source of truth when a local database write is unavailable.
      }
    });
  }
}

enum _InboxOperation { idle, initialLoad, refresh, markRead, move }

InboxSnapshot _withoutReadItems(InboxSnapshot source, List<InboxItem> reads) {
  if (reads.isEmpty) return source;
  final Set<String> postIds = reads
      .expand((InboxItem item) => item.postIds)
      .toSet();
  final Set<String> readDialogIds = reads
      .whereType<DirectMessageBundleInboxItem>()
      .map((DirectMessageBundleInboxItem item) => item.channelId)
      .toSet();
  final Map<String, DateTime> threadCutoffs = <String, DateTime>{};
  for (final ThreadInboxItem item in reads.whereType<ThreadInboxItem>()) {
    final DateTime? previous = threadCutoffs[item.thread.id];
    if (previous == null || item.lastActivityAt.isAfter(previous)) {
      threadCutoffs[item.thread.id] = item.lastActivityAt;
    }
  }
  final List<InboxItem> items = <InboxItem>[];
  for (final InboxItem item in source.newItems) {
    switch (item) {
      case ThreadInboxItem():
        final DateTime? cutoff = threadCutoffs[item.thread.id];
        if (cutoff == null || item.lastActivityAt.isAfter(cutoff)) {
          items.add(item);
        }
      case ChannelPostInboxItem():
        if (!postIds.contains(item.post.id)) items.add(item);
      case DirectMessageBundleInboxItem():
        if (readDialogIds.contains(item.channelId)) continue;
        final Set<String> retained = item.postIds.toSet()..removeAll(postIds);
        if (retained.isNotEmpty) {
          items.add(
            retained.length == item.messages.length
                ? item
                : item.retainingPostIds(retained),
          );
        }
    }
  }
  items.sort((InboxItem a, InboxItem b) {
    final int byActivity = b.lastActivityAt.compareTo(a.lastActivityAt);
    return byActivity == 0 ? a.key.compareTo(b.key) : byActivity;
  });
  return InboxSnapshot(
    newItems: items,
    postponedItems: source.postponedItems,
    builtAt: source.builtAt,
    hasIncompleteMentionReconstruction:
        source.hasIncompleteMentionReconstruction,
  );
}

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mattermost_flutter/src/domain/models/auth_session.dart';
import 'package:mattermost_flutter/src/domain/models/channel.dart';
import 'package:mattermost_flutter/src/domain/models/post.dart';
import 'package:mattermost_flutter/src/domain/models/rich_attachment.dart';
import 'package:mattermost_flutter/src/domain/models/thread.dart';
import 'package:mattermost_flutter/src/features/inbox/domain/models/inbox_candidate.dart';
import 'package:mattermost_flutter/src/features/inbox/domain/models/inbox_counters.dart';
import 'package:mattermost_flutter/src/features/inbox/domain/models/inbox_item.dart';
import 'package:mattermost_flutter/src/features/inbox/domain/models/inbox_realtime_event.dart';
import 'package:mattermost_flutter/src/features/inbox/domain/models/postponed_reference.dart';
import 'package:mattermost_flutter/src/features/inbox/domain/repositories/inbox_repository.dart';
import 'package:mattermost_flutter/src/features/inbox/domain/repositories/postponed_repository.dart';
import 'package:mattermost_flutter/src/features/inbox/presentation/inbox_page.dart';
import 'package:mattermost_flutter/src/features/inbox/presentation/inbox_strings.dart';
import 'package:mattermost_flutter/src/ui/messages/mattermost_markdown.dart';
import 'package:mattermost_flutter/src/ui/messages/widgets/message_content.dart';
import 'package:mattermost_flutter/src/ui/messages/widgets/message_primitives.dart';
import 'package:mattermost_flutter/src/ui/ui_providers.dart';

void main() {
  testWidgets('thread cards render recent replies at adaptive widths', (
    WidgetTester tester,
  ) async {
    addTearDown(() => tester.view.resetPhysicalSize());
    addTearDown(() => tester.view.resetDevicePixelRatio());
    tester.view.devicePixelRatio = 1;
    final String emoji = '👨‍👩‍👧‍👦';
    final String longReply =
        'This reply keeps its complete message, including formatting, line '
        'breaks, and emoji $emoji. It continues past the old preview limit.\n'
        'This suffix remains visible.';
    final List<Post> replies = [
      _reply(
        'one',
        'Short **reply**',
        sentAt: DateTime.now().subtract(const Duration(minutes: 5)),
      ),
      _reply(
        'two',
        longReply,
        sentAt: DateTime.now().subtract(const Duration(hours: 2)),
      ),
      Post(
        id: 'three',
        rootId: 'root',
        channelId: 'channel',
        author: const PostAuthor(id: 'other', displayName: 'Other'),
        sentAt: DateTime.utc(2026),
        message: '![image](/x.png)',
        attachments: const [
          PostAttachment(
            id: 'file',
            name: 'report.pdf',
            size: 100,
            mimeType: 'application/pdf',
          ),
        ],
      ),
    ];
    for (final double width in [390, 699, 700, 1119, 1120, 1280]) {
      InboxItem? opened;
      tester.view.physicalSize = Size(width, 1400);
      await tester.pumpWidget(
        ProviderScope(
          key: ValueKey(width),
          overrides: [
            authSessionProvider.overrideWithValue(_session),
            inboxRepositoryProvider.overrideWithValue(
              _InboxRepository(
                InboxSnapshot(newItems: [_threadWithReplies(replies)]),
              ),
            ),
            postponedRepositoryProvider.overrideWithValue(
              const _PostponedRepository(),
            ),
          ],
          child: MaterialApp(
            theme: ThemeData(
              brightness: width < 700 ? Brightness.light : Brightness.dark,
            ),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: TextScaler.linear(2)),
              child: child!,
            ),
            home: InboxPage(onOpenItem: (item) => opened = item),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final Finder separator = find.text(InboxStrings.recentMessages(3));
      expect(separator, findsOneWidget);
      expect(
        tester.getTopLeft(separator).dy,
        greaterThan(tester.getBottomLeft(find.byType(MessageContent).first).dy),
      );
      expect(
        tester.getBottomLeft(separator).dy,
        lessThan(
          tester.getTopLeft(find.text('Short reply', findRichText: true)).dy,
        ),
      );
      final Finder replyTime = find.byKey(
        const ValueKey<String>('inbox-reply-time-one'),
      );
      expect(tester.widget<Text>(replyTime).data, '5 minutes ago');
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey<String>('inbox-reply-time-two')),
            )
            .data,
        '2 hours ago',
      );
      expect(
        tester.getBottomLeft(replyTime).dy,
        lessThan(
          tester.getTopLeft(find.text('Short reply', findRichText: true)).dy,
        ),
      );
      expect(find.text('Short reply', findRichText: true), findsOneWidget);
      expect(
        find.textContaining('This suffix remains visible.', findRichText: true),
        findsOneWidget,
      );
      expect(find.text('report.pdf'), findsOneWidget);
      expect(find.byType(MessageContent), findsNWidgets(4));
      expect(find.byType(MattermostMarkdown), findsNWidgets(4));
      final List<MattermostMarkdown> rendered = tester
          .widgetList<MattermostMarkdown>(find.byType(MattermostMarkdown))
          .toList();
      expect(rendered.map((markdown) => markdown.data), contains(longReply));
      expect(
        rendered.every((markdown) => !markdown.enableTextSelection),
        isTrue,
      );
      expect(
        rendered.every((markdown) => markdown.serverUrl == _session.serverUrl),
        isTrue,
      );
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is Image &&
              widget.image is NetworkImage &&
              (widget.image as NetworkImage).url ==
                  'https://chat.example.test/x.png',
        ),
        findsOneWidget,
      );
      expect(find.byType(MessageAvatar), findsNWidgets(4));
      final double avatarCenter = tester
          .getCenter(find.byType(MessageAvatar).first)
          .dx;
      final double contentStart = tester
          .getTopLeft(
            find.byKey(const ValueKey<String>('inbox-source-thread:root')),
          )
          .dx;
      for (final Post reply in replies) {
        final Finder replyRow = find.byKey(
          ValueKey<String>('inbox-reply-${reply.id}'),
        );
        expect(
          tester
              .getCenter(
                find.descendant(
                  of: replyRow,
                  matching: find.byType(MessageAvatar),
                ),
              )
              .dx,
          avatarCenter,
        );
        expect(
          tester
              .getTopLeft(
                find.byKey(ValueKey<String>('inbox-reply-time-${reply.id}')),
              )
              .dx,
          contentStart,
        );
      }
      expect(
        tester.getTopLeft(find.text('Short reply', findRichText: true)).dx,
        contentStart,
      );
      for (final String id in ['one', 'two']) {
        final Finder dot = find.byKey(
          ValueKey<String>('inbox-reply-unread-$id'),
        );
        final Finder row = find.byKey(ValueKey<String>('inbox-reply-$id'));
        expect(dot, findsOneWidget);
        expect(tester.getRect(dot).right, tester.getRect(row).right);
        expect(
          tester.getRect(dot).left,
          greaterThan(tester.getTopLeft(replyTime).dx),
        );
      }
      expect(
        find.byKey(const ValueKey<String>('inbox-reply-unread-three')),
        findsNothing,
      );
      expect(
        find.bySemanticsLabel(RegExp(InboxStrings.unreadReply)),
        findsWidgets,
      );
      expect(tester.takeException(), isNull);
      await tester.tap(find.text('Short reply', findRichText: true));
      await tester.pumpAndSettle();
      expect(opened?.key, 'thread:root');
    }
  });

  for (final bool postponed in [false, true]) {
    testWidgets('attachment-only replies render with postponed=$postponed', (
      WidgetTester tester,
    ) async {
      final ThreadInboxItem item = _threadWithReplies([
        Post(
          id: 'attachment-only',
          rootId: 'root',
          channelId: 'channel',
          author: const PostAuthor(id: 'other', displayName: 'Other'),
          sentAt: DateTime.utc(2026),
          message: '',
          attachments: const [
            PostAttachment(
              id: 'report',
              name: 'report.pdf',
              size: 100,
              mimeType: 'application/pdf',
            ),
          ],
          richAttachments: const [
            RichAttachment(title: 'Build result', text: '**Success**'),
          ],
        ),
      ]);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authSessionProvider.overrideWithValue(_session),
            inboxRepositoryProvider.overrideWithValue(
              _InboxRepository(
                InboxSnapshot(
                  newItems: postponed ? [] : [item],
                  postponedItems: postponed ? [item] : [],
                ),
              ),
            ),
            postponedRepositoryProvider.overrideWithValue(
              const _PostponedRepository(),
            ),
          ],
          child: MaterialApp(home: InboxPage(onOpenItem: (_) {})),
        ),
      );
      await tester.pumpAndSettle();
      if (postponed) {
        await tester.tap(find.text(InboxStrings.postponed));
        await tester.pumpAndSettle();
      }
      expect(find.text('report.pdf'), findsOneWidget);
      expect(find.text('Build result', findRichText: true), findsOneWidget);
      expect(find.text('Success', findRichText: true), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final (String name, int unreadReplies, bool postponed) in [
    ('unread thread', 10, false),
    ('read thread', 0, false),
    ('postponed thread', 10, true),
  ]) {
    testWidgets('reply dots respect the inclusive read boundary in $name', (
      WidgetTester tester,
    ) async {
      final DateTime boundary = DateTime.utc(2026, 9, 3);
      final ThreadInboxItem item = ThreadInboxItem(
        thread: FollowedThread(
          root: _post('root', 'Thread root'),
          replyCount: 20,
          lastReplyAt: boundary.add(const Duration(milliseconds: 1)),
          lastViewedAt: boundary,
          unreadReplies: unreadReplies,
          unreadMentions: 2,
        ),
        channel: _channel(),
        teamId: 'team',
        latestReplies: [
          _reply(
            'before',
            'Read before',
            sentAt: boundary.subtract(const Duration(milliseconds: 1)),
          ),
          _reply('at', 'Read at boundary', sentAt: boundary),
          _reply(
            'after',
            'After boundary',
            sentAt: boundary.add(const Duration(milliseconds: 1)),
          ),
        ],
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authSessionProvider.overrideWithValue(_session),
            inboxRepositoryProvider.overrideWithValue(
              _InboxRepository(
                InboxSnapshot(
                  newItems: postponed ? [] : [item],
                  postponedItems: postponed ? [item] : [],
                ),
              ),
            ),
            postponedRepositoryProvider.overrideWithValue(
              const _PostponedRepository(),
            ),
          ],
          child: MaterialApp(home: InboxPage(onOpenItem: (_) {})),
        ),
      );
      await tester.pumpAndSettle();
      if (postponed) {
        await tester.tap(find.text(InboxStrings.postponed));
        await tester.pumpAndSettle();
        expect(find.text('Has'), findsNothing);
      }
      expect(find.text('Read before'), findsOneWidget);
      expect(find.text('Read at boundary'), findsOneWidget);
      expect(find.text('After boundary'), findsOneWidget);
      expect(
        find.byKey(const ValueKey<String>('inbox-reply-unread-before')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('inbox-reply-unread-at')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('inbox-reply-unread-after')),
        unreadReplies > 0 && !postponed ? findsOneWidget : findsNothing,
      );
    });
  }

  testWidgets(
    'realtime preview refresh preserves replies while loading or failing',
    (WidgetTester tester) async {
      final StreamController<InboxRealtimeEvent> realtime = StreamController();
      addTearDown(realtime.close);
      final Completer<InboxSnapshot> refresh = Completer();
      final _SequencedInboxRepository repository = _SequencedInboxRepository(
        [
          () async => InboxSnapshot(
            newItems: [
              _threadWithReplies([_reply('old', 'Earlier reply')]),
            ],
          ),
          () => refresh.future,
          () async => throw StateError('offline'),
        ],
        counters: InboxCounters.empty,
        realtime: realtime.stream,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authSessionProvider.overrideWithValue(_session),
            inboxRepositoryProvider.overrideWithValue(repository),
            postponedRepositoryProvider.overrideWithValue(
              const _PostponedRepository(),
            ),
          ],
          child: MaterialApp(home: InboxPage(onOpenItem: (_) {})),
        ),
      );
      await tester.pumpAndSettle();
      realtime.add(const InboxRefreshRequired());
      await tester.pump();
      await tester.pump();
      expect(find.text('Earlier reply'), findsOneWidget);
      refresh.complete(
        InboxSnapshot(
          newItems: [
            _threadWithReplies([_reply('new', 'Latest reply')]),
          ],
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Earlier reply'), findsNothing);
      expect(find.text('Latest reply'), findsOneWidget);
      expect(find.text(InboxStrings.recentMessages(1)), findsOneWidget);
      realtime.add(const InboxRefreshRequired());
      await tester.pumpAndSettle();
      expect(find.text('Latest reply'), findsOneWidget);
      expect(find.text(InboxStrings.refreshFailed), findsOneWidget);
      expect(repository.loadCalls, 3);
    },
  );

  testWidgets('shows stored tab counts while the first snapshot is loading', (
    WidgetTester tester,
  ) async {
    final Completer<InboxSnapshot> snapshot = Completer<InboxSnapshot>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authSessionProvider.overrideWithValue(_session),
          inboxRepositoryProvider.overrideWithValue(
            _SequencedInboxRepository(
              <Future<InboxSnapshot> Function()>[() => snapshot.future],
              counters: const InboxCounters(
                newMessages: 7,
                postponedMessages: 3,
              ),
            ),
          ),
          postponedRepositoryProvider.overrideWithValue(
            const _PostponedRepository(),
          ),
        ],
        child: MaterialApp(home: InboxPage(onOpenItem: (_) {})),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey<String>('inbox-new-count')))
          .data,
      '7',
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey<String>('inbox-postponed-count')),
          )
          .data,
      '3',
    );

    snapshot.complete(InboxSnapshot());
    await tester.pumpAndSettle();
  });

  testWidgets('retries an initial Inbox load without discarding tab counts', (
    WidgetTester tester,
  ) async {
    final _SequencedInboxRepository repository = _SequencedInboxRepository(
      <Future<InboxSnapshot> Function()>[
        () async => throw StateError('offline'),
        () async => InboxSnapshot(),
      ],
      counters: const InboxCounters(newMessages: 5, postponedMessages: 1),
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authSessionProvider.overrideWithValue(_session),
          inboxRepositoryProvider.overrideWithValue(repository),
          postponedRepositoryProvider.overrideWithValue(
            const _PostponedRepository(),
          ),
        ],
        child: MaterialApp(home: InboxPage(onOpenItem: (_) {})),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text(InboxStrings.loadFailed), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey<String>('inbox-new-count')))
          .data,
      '5',
    );

    await tester.tap(find.text(InboxStrings.retry));
    await tester.pumpAndSettle();

    expect(repository.loadCalls, 2);
    expect(find.text(InboxStrings.emptyNew), findsOneWidget);
  });

  testWidgets('refresh indicator reloads Inbox and replaces the snapshot', (
    WidgetTester tester,
  ) async {
    final Completer<InboxSnapshot> refresh = Completer<InboxSnapshot>();
    final InboxItem initialItem = ChannelPostInboxItem(
      candidate: _candidate('initial', 'Initial message'),
    );
    final InboxItem refreshedItem = ChannelPostInboxItem(
      candidate: _candidate('refreshed', 'Refreshed message'),
    );
    final _SequencedInboxRepository repository = _SequencedInboxRepository(
      <Future<InboxSnapshot> Function()>[
        () async => InboxSnapshot(newItems: <InboxItem>[initialItem]),
        () => refresh.future,
      ],
      counters: InboxCounters.empty,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authSessionProvider.overrideWithValue(_session),
          inboxRepositoryProvider.overrideWithValue(repository),
          postponedRepositoryProvider.overrideWithValue(
            const _PostponedRepository(),
          ),
        ],
        child: MaterialApp(home: InboxPage(onOpenItem: (_) {})),
      ),
    );
    await tester.pumpAndSettle();

    unawaited(
      tester
          .state<RefreshIndicatorState>(find.byType(RefreshIndicator).first)
          .show(),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();

    expect(repository.loadCalls, 2);
    expect(find.text('Initial message'), findsOneWidget);

    refresh.complete(InboxSnapshot(newItems: <InboxItem>[refreshedItem]));
    await tester.pumpAndSettle();

    expect(find.text('Initial message'), findsNothing);
    expect(find.text('Refreshed message'), findsOneWidget);
  });

  testWidgets('pulling down refreshes an empty Inbox', (
    WidgetTester tester,
  ) async {
    final _SequencedInboxRepository repository = _SequencedInboxRepository(
      <Future<InboxSnapshot> Function()>[
        () async => InboxSnapshot(),
        () async => InboxSnapshot(),
      ],
      counters: InboxCounters.empty,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authSessionProvider.overrideWithValue(_session),
          inboxRepositoryProvider.overrideWithValue(repository),
          postponedRepositoryProvider.overrideWithValue(
            const _PostponedRepository(),
          ),
        ],
        child: MaterialApp(home: InboxPage(onOpenItem: (_) {})),
      ),
    );
    await tester.pumpAndSettle();

    await tester.drag(find.byType(CustomScrollView), const Offset(0, 300));
    await tester.pumpAndSettle();

    expect(repository.loadCalls, 2);
    expect(find.text(InboxStrings.emptyNew), findsOneWidget);
  });

  testWidgets('shows red, yellow and green realtime connection indicators', (
    WidgetTester tester,
  ) async {
    final StreamController<InboxRealtimeEvent> realtime =
        StreamController<InboxRealtimeEvent>();
    addTearDown(realtime.close);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authSessionProvider.overrideWithValue(_session),
          inboxRepositoryProvider.overrideWithValue(
            _InboxRepository(InboxSnapshot(), realtime: realtime.stream),
          ),
          postponedRepositoryProvider.overrideWithValue(
            const _PostponedRepository(),
          ),
        ],
        child: MaterialApp(home: InboxPage(onOpenItem: (_) {})),
      ),
    );
    await tester.pumpAndSettle();

    final Finder indicator = find.byKey(
      const ValueKey<String>('inbox-connection-indicator'),
    );
    expect(indicator, findsOneWidget);
    expect(find.byTooltip('Inbox realtime is disconnected'), findsOneWidget);
    expect(
      tester
          .widget<Container>(
            find.descendant(of: indicator, matching: find.byType(Container)),
          )
          .decoration,
      isA<BoxDecoration>().having(
        (BoxDecoration decoration) => decoration.color,
        'color',
        Colors.red,
      ),
    );

    realtime.add(
      const InboxConnectionChanged(InboxConnectionStatus.connecting),
    );
    await tester.pumpAndSettle();

    expect(find.byTooltip('Inbox realtime is connecting'), findsOneWidget);
    expect(
      tester
          .widget<Container>(
            find.descendant(of: indicator, matching: find.byType(Container)),
          )
          .decoration,
      isA<BoxDecoration>().having(
        (BoxDecoration decoration) => decoration.color,
        'color',
        Colors.amber,
      ),
    );

    realtime.add(const InboxConnectionChanged(InboxConnectionStatus.connected));
    await tester.pumpAndSettle();

    expect(find.byTooltip('Inbox realtime is connected'), findsOneWidget);
    expect(
      tester
          .widget<Container>(
            find.descendant(of: indicator, matching: find.byType(Container)),
          )
          .decoration,
      isA<BoxDecoration>().having(
        (BoxDecoration decoration) => decoration.color,
        'color',
        Colors.green,
      ),
    );
  });

  testWidgets(
    'shows plain headers, update tags, markdown, and newest activity first',
    (WidgetTester tester) async {
      await tester.binding.setSurfaceSize(const Size(1000, 1800));
      addTearDown(() => tester.binding.setSurfaceSize(null));
      final List<InboxItem> items = _items();
      final _InboxRepository repository = _InboxRepository(
        InboxSnapshot(newItems: items),
      );
      InboxItem? opened;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authSessionProvider.overrideWithValue(_session),
            inboxRepositoryProvider.overrideWithValue(repository),
            postponedRepositoryProvider.overrideWithValue(
              const _PostponedRepository(),
            ),
          ],
          child: MaterialApp(
            home: InboxPage(onOpenItem: (InboxItem item) => opened = item),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Mentions'), findsNothing);
      expect(find.text('Direct Messages'), findsNothing);
      expect(find.text('Threads'), findsNothing);
      expect(find.text('Thread in Town Square'), findsNothing);
      expect(find.text('@dev-team in Town Square'), findsNothing);
      expect(find.text('You mentioned in Town Square'), findsNothing);
      expect(find.text('Direct message'), findsOneWidget);
      expect(find.text('Town Square'), findsNWidgets(4));
      expect(
        tester
            .widget<Text>(
              find.byKey(const ValueKey<String>('inbox-source-thread:root')),
            )
            .data,
        'Town Square',
      );
      expect(find.text('new mention'), findsOneWidget);
      expect(find.text('messages since'), findsOneWidget);
      expect(find.text('new messages, last one at'), findsNothing);
      final Finder dmSinceDate = find.byKey(
        const ValueKey<String>('inbox-update-trailing-tag-direct:dm:dm-1-0-0'),
      );
      final String firstMessageDate = MaterialLocalizations.of(
        tester.element(dmSinceDate),
      ).formatMediumDate(DateTime.utc(2026, 9, 4).toLocal());
      expect(
        find.descendant(of: dmSinceDate, matching: find.text(firstMessageDate)),
        findsOneWidget,
      );
      expect(find.text('mentioned'), findsNWidgets(2));
      expect(find.text('You'), findsOneWidget);
      expect(find.text('@dev-team'), findsOneWidget);
      expect(find.text('New post in a channel'), findsOneWidget);
      expect(find.byType(Card), findsNWidgets(5));
      expect(find.byType(MattermostMarkdown), findsNWidgets(5));
      expect(
        tester
            .widgetList<MattermostMarkdown>(find.byType(MattermostMarkdown))
            .map((MattermostMarkdown markdown) => markdown.data),
        contains('**latest DM**'),
      );
      expect(
        find.byKey(const ValueKey<String>('inbox-updates-thread:root')),
        findsOneWidget,
      );
      expect(
        find.byKey(const ValueKey<String>('thread-participant-summary-root')),
        findsNothing,
      );
      expect(
        find.byKey(
          const ValueKey<String>('inbox-update-tag-direct:dm:dm-1-0-0'),
        ),
        findsOneWidget,
      );
      expect(find.text(InboxStrings.read), findsNWidgets(5));
      expect(find.text(InboxStrings.postpone), findsNWidgets(5));

      final List<String> newestFirst = <String>[
        'direct:dm:dm-1',
        'thread:root',
        'post:group',
        'post:mention',
        'post:channel',
      ];
      final List<double> itemTops = newestFirst
          .map(
            (String key) => tester
                .getTopLeft(find.byKey(ValueKey<String>('inbox-item-$key')))
                .dy,
          )
          .toList();
      expect(itemTops, orderedEquals(itemTops.toList()..sort()));

      final Rect cardRect = tester.getRect(
        find.ancestor(
          of: find.byKey(const ValueKey<String>('inbox-item-post:mention')),
          matching: find.byType(Card),
        ),
      );
      final Finder read = find.byKey(
        const ValueKey<String>('read-post:mention'),
      );
      final Finder postpone = find.byKey(
        const ValueKey<String>('postpone-post:mention'),
      );
      expect(cardRect.contains(tester.getCenter(read)), isTrue);
      expect(cardRect.contains(tester.getCenter(postpone)), isTrue);
      expect(
        tester
            .widget<Card>(find.ancestor(of: read, matching: find.byType(Card)))
            .elevation,
        0,
      );

      await tester.tap(
        find.byKey(const ValueKey<String>('inbox-item-post:mention')),
      );
      expect(opened, same(items[1]));

      opened = null;
      await tester.tap(
        find.descendant(
          of: find.byKey(const ValueKey<String>('inbox-updates-post:mention')),
          matching: find.text('mentioned'),
        ),
      );
      expect(opened, same(items[1]));

      final Finder mentionCard = find.ancestor(
        of: find.byKey(const ValueKey<String>('inbox-item-post:mention')),
        matching: find.byType(Card),
      );
      expect(
        find.descendant(of: mentionCard, matching: find.byType(SelectionArea)),
        findsNothing,
      );
    },
  );

  testWidgets(
    'uses the CRT mention count for a direct thread without specific labels',
    (WidgetTester tester) async {
      final ThreadInboxItem item = ThreadInboxItem(
        thread: FollowedThread(
          root: _post('direct-root', 'thread root', direct: true),
          replyCount: 1,
          lastReplyAt: DateTime.utc(2026, 9, 4),
          lastViewedAt: DateTime.utc(2026, 9, 3),
          unreadReplies: 1,
          unreadMentions: 1,
        ),
        channel: _channel(direct: true),
        teamId: 'team',
        unreadMentionDetails: InboxThreadMentionDetails(),
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authSessionProvider.overrideWithValue(_session),
            inboxRepositoryProvider.overrideWithValue(
              _InboxRepository(InboxSnapshot(newItems: <InboxItem>[item])),
            ),
            postponedRepositoryProvider.overrideWithValue(
              const _PostponedRepository(),
            ),
          ],
          child: MaterialApp(home: InboxPage(onOpenItem: (_) {})),
        ),
      );
      await tester.pumpAndSettle();

      final Finder updates = find.byKey(
        const ValueKey<String>('inbox-updates-thread:direct-root'),
      );
      expect(updates, findsOneWidget);
      expect(
        find.descendant(of: updates, matching: find.text('mentioned')),
        findsNothing,
      );
      expect(find.text('new mention'), findsOneWidget);
      expect(
        find.byKey(
          const ValueKey<String>('inbox-update-tag-thread:direct-root-0-0'),
        ),
        findsOneWidget,
      );
    },
  );

  for (final (String name, InboxThreadMentionDetails? details, int count) in [
    (
      'mixed',
      InboxThreadMentionDetails(
        groupMentionHandles: const ['@boys'],
        unclassifiedCount: 1,
      ),
      2,
    ),
    ('generic only', InboxThreadMentionDetails(unclassifiedCount: 1), 1),
    ('missing details', null, 2),
    ('specific only', InboxThreadMentionDetails(mentionsCurrentUser: true), 2),
    ('unread replies only', null, 0),
  ]) {
    testWidgets('shows only the highlighted mention count for $name', (
      WidgetTester tester,
    ) async {
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      tester.view.devicePixelRatio = 1;
      final ThreadInboxItem item = ThreadInboxItem(
        thread: FollowedThread(
          root: _post('root', 'Root message'),
          replyCount: 5,
          lastReplyAt: DateTime.utc(2026, 9, 4),
          lastViewedAt: DateTime.utc(2026, 9, 3),
          unreadReplies: 5,
          unreadMentions: count,
          participants: List<PostAuthor>.generate(
            6,
            (int index) => PostAuthor(
              id: 'participant-$index',
              displayName: 'Participant $index',
            ),
          ),
        ),
        channel: _channel(),
        teamId: 'team',
        unreadMentionDetails: details,
      );
      for (final double width in [390, 1280]) {
        tester.view.physicalSize = Size(width, 1000);
        await tester.pumpWidget(
          ProviderScope(
            key: ValueKey(width),
            overrides: [
              authSessionProvider.overrideWithValue(_session),
              inboxRepositoryProvider.overrideWithValue(
                _InboxRepository(InboxSnapshot(newItems: [item])),
              ),
              postponedRepositoryProvider.overrideWithValue(
                const _PostponedRepository(),
              ),
            ],
            child: MaterialApp(
              builder: (context, child) => MediaQuery(
                data: MediaQuery.of(
                  context,
                ).copyWith(textScaler: TextScaler.linear(2)),
                child: child!,
              ),
              home: InboxPage(onOpenItem: (_) {}),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('5 new replies'), findsNothing);
        expect(find.text('new replies, last one at'), findsNothing);
        expect(find.text('You'), findsNothing);
        expect(find.text('mentioned'), findsNothing);
        expect(find.text('@boys'), findsNothing);
        expect(find.text('Has mentions'), findsNothing);
        expect(find.byType(MessageAvatar), findsOneWidget); // root only
        expect(find.text('+3'), findsNothing);
        final Finder updates = find.byKey(
          const ValueKey<String>('inbox-updates-thread:root'),
        );
        if (count > 0) {
          expect(updates, findsOneWidget);
          expect(find.text('Has'), findsNothing);
          expect(find.text('has'), findsNothing);
          final Finder noun = find.text(
            count == 1 ? 'new mention' : 'new mentions',
          );
          expect(noun, findsOneWidget);
          expect(
            find.ancestor(of: noun, matching: find.byType(DecoratedBox)),
            findsNothing,
          );
          final Finder counter = find.byKey(
            const ValueKey<String>('inbox-update-tag-thread:root-0-0'),
          );
          final Finder label = find.descendant(
            of: counter,
            matching: find.text('$count'),
          );
          expect(label, findsOneWidget);
          final ColorScheme colors = Theme.of(
            tester.element(counter),
          ).colorScheme;
          final DecoratedBox highlight = tester.widget<DecoratedBox>(
            find.descendant(of: counter, matching: find.byType(DecoratedBox)),
          );
          expect(
            (highlight.decoration as BoxDecoration).color,
            colors.primaryContainer,
          );
          expect(
            tester.widget<Text>(label).style?.color,
            colors.onPrimaryContainer,
          );
        } else {
          expect(updates, findsNothing);
          expect(find.text('new mentions'), findsNothing);
        }
        expect(tester.takeException(), isNull);
      }
    });
  }

  testWidgets('shows exact message counts on both Inbox tabs', (
    WidgetTester tester,
  ) async {
    final List<InboxItem> items = _items();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authSessionProvider.overrideWithValue(_session),
          inboxRepositoryProvider.overrideWithValue(
            _InboxRepository(
              InboxSnapshot(
                newItems: items,
                postponedItems: <InboxItem>[items.first, items.last],
              ),
            ),
          ),
          postponedRepositoryProvider.overrideWithValue(
            const _PostponedRepository(),
          ),
        ],
        child: MaterialApp(home: InboxPage(onOpenItem: (_) {})),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      tester
          .widget<Text>(find.byKey(const ValueKey<String>('inbox-new-count')))
          .data,
      '6',
    );
    expect(
      tester
          .widget<Text>(
            find.byKey(const ValueKey<String>('inbox-postponed-count')),
          )
          .data,
      '3',
    );
    expect(
      tester
          .getRect(find.byKey(const ValueKey<String>('inbox-new-count')))
          .left,
      greaterThan(tester.getRect(find.text(InboxStrings.newItems)).right),
    );
  });

  testWidgets('Postponed hides reasons and orders by add time at both widths', (
    WidgetTester tester,
  ) async {
    final DateTime firstSent = DateTime.utc(2026, 8, 1, 10);
    final DateTime lastSent = DateTime.utc(2026, 8, 2, 10);
    final InboxItem oldMessage = ChannelPostInboxItem(
      candidate: _candidate(
        'old',
        'Older message saved last',
        reason: InboxAttentionReason.allMessagesSubscription,
        sentAt: firstSent,
      ),
      postponedAt: DateTime.utc(2026, 9, 2),
    );
    final InboxItem newMessage = ChannelPostInboxItem(
      candidate: _candidate(
        'new',
        'Newer message saved first',
        sentAt: lastSent,
      ),
      postponedAt: DateTime.utc(2026, 9, 1),
    );
    final InboxSnapshot snapshot = InboxSnapshot(
      newItems: <InboxItem>[
        ChannelPostInboxItem(
          candidate: _candidate(
            'new-queue',
            'New queue message',
            reason: InboxAttentionReason.allMessagesSubscription,
          ),
        ),
      ],
      postponedItems: <InboxItem>[newMessage, oldMessage],
    );

    addTearDown(() => tester.binding.setSurfaceSize(null));
    for (final Size size in <Size>[
      const Size(360, 900),
      const Size(1200, 900),
    ]) {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authSessionProvider.overrideWithValue(_session),
            inboxRepositoryProvider.overrideWithValue(
              _InboxRepository(snapshot),
            ),
            postponedRepositoryProvider.overrideWithValue(
              const _PostponedRepository(),
            ),
          ],
          child: MediaQuery(
            data: MediaQueryData(size: size, textScaler: TextScaler.linear(2)),
            child: MaterialApp(
              home: InboxPage(
                key: ValueKey<double>(size.width),
                onOpenItem: (_) {},
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text(InboxStrings.newPostInChannel), findsOneWidget);
      await tester.tap(find.text(InboxStrings.postponed));
      await tester.pumpAndSettle();

      expect(find.text(InboxStrings.newPostInChannel), findsNothing);
      expect(find.text(InboxStrings.mentioned), findsNothing);
      expect(
        find.byKey(const ValueKey<String>('inbox-updates-post:old')),
        findsNothing,
      );
      expect(
        find.byKey(const ValueKey<String>('inbox-updates-post:new')),
        findsNothing,
      );
      expect(
        tester
            .getTopLeft(
              find.byKey(const ValueKey<String>('inbox-item-post:old')),
            )
            .dy,
        lessThan(
          tester
              .getTopLeft(
                find.byKey(const ValueKey<String>('inbox-item-post:new')),
              )
              .dy,
        ),
      );
      final Finder oldCard = find.ancestor(
        of: find.byKey(const ValueKey<String>('inbox-item-post:old')),
        matching: find.byType(Card),
      );
      expect(
        find.descendant(
          of: oldCard,
          matching: find.text(
            formatMessageTimestamp(sentAt: firstSent, locale: 'en-US'),
          ),
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('uses only the channel name for non-person channel triggers', (
    WidgetTester tester,
  ) async {
    final InboxPostCandidate message = _candidate(
      'keyword',
      'Keyword notification',
      reason: InboxAttentionReason.keywordMention,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authSessionProvider.overrideWithValue(_session),
          inboxRepositoryProvider.overrideWithValue(
            _InboxRepository(
              InboxSnapshot(
                newItems: <InboxItem>[ChannelPostInboxItem(candidate: message)],
              ),
            ),
          ),
          postponedRepositoryProvider.overrideWithValue(
            const _PostponedRepository(),
          ),
        ],
        child: MaterialApp(home: InboxPage(onOpenItem: (_) {})),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Town Square'), findsOneWidget);
    expect(find.text('You mentioned in Town Square'), findsNothing);
  });

  testWidgets('hides update details for a single direct message', (
    WidgetTester tester,
  ) async {
    final InboxPostCandidate message = _candidate(
      'single-dm',
      'Only unread direct message',
      direct: true,
    );
    final InboxItem item = DirectMessageBundleInboxItem(
      channelId: 'dm',
      authorId: 'other',
      automationClass: InboxAutomationClass.person,
      messages: <InboxPostCandidate>[message],
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authSessionProvider.overrideWithValue(_session),
          inboxRepositoryProvider.overrideWithValue(
            _InboxRepository(InboxSnapshot(newItems: <InboxItem>[item])),
          ),
          postponedRepositoryProvider.overrideWithValue(
            const _PostponedRepository(),
          ),
        ],
        child: MaterialApp(home: InboxPage(onOpenItem: (_) {})),
      ),
    );
    await tester.pumpAndSettle();

    expect(
      find.byKey(const ValueKey<String>('inbox-updates-direct:dm:single-dm')),
      findsNothing,
    );
    expect(find.text('message since'), findsNothing);
    expect(find.text('Only unread direct message'), findsOneWidget);
  });

  testWidgets('compact and expanded layouts support large text', (
    WidgetTester tester,
  ) async {
    final InboxItem item = _items().last;
    Future<void> pumpAt(Size size) async {
      await tester.binding.setSurfaceSize(size);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authSessionProvider.overrideWithValue(_session),
            inboxRepositoryProvider.overrideWithValue(
              _InboxRepository(InboxSnapshot(newItems: <InboxItem>[item])),
            ),
            postponedRepositoryProvider.overrideWithValue(
              const _PostponedRepository(),
            ),
          ],
          child: MediaQuery(
            data: MediaQueryData(size: size, textScaler: TextScaler.linear(2)),
            child: MaterialApp(home: InboxPage(onOpenItem: (_) {})),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('messages since'), findsOneWidget);
    }

    addTearDown(() => tester.binding.setSurfaceSize(null));
    await pumpAt(const Size(360, 900));
    final double compactWidth = tester.getSize(find.byType(Card).first).width;
    expect(compactWidth, lessThanOrEqualTo(344));

    await pumpAt(const Size(1200, 900));
    final double expandedWidth = tester.getSize(find.byType(Card).first).width;
    expect(expandedWidth, lessThanOrEqualTo(760));
    expect(expandedWidth, greaterThan(compactWidth));
  });

  testWidgets('read action marks the item without opening its row', (
    WidgetTester tester,
  ) async {
    final InboxItem mention = _items()[1];
    final _InboxRepository repository = _InboxRepository(
      InboxSnapshot(newItems: <InboxItem>[mention]),
    );
    InboxItem? opened;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authSessionProvider.overrideWithValue(_session),
          inboxRepositoryProvider.overrideWithValue(repository),
          postponedRepositoryProvider.overrideWithValue(
            const _PostponedRepository(),
          ),
        ],
        child: MaterialApp(
          home: InboxPage(onOpenItem: (InboxItem item) => opened = item),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('Done'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey<String>('read-post:mention')));
    await tester.pumpAndSettle();

    expect(repository.markedRead, same(mention));
    expect(opened, isNull);
    expect(find.text('No new messages'), findsOneWidget);
  });

  testWidgets('postpone and remove actions update the postponed preference', (
    WidgetTester tester,
  ) async {
    final InboxItem item = ChannelPostInboxItem(
      candidate: _candidate('later', 'Review later'),
    );
    final _RecordingPostponedRepository postponed =
        _RecordingPostponedRepository();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authSessionProvider.overrideWithValue(_session),
          inboxRepositoryProvider.overrideWithValue(
            _InboxRepository(InboxSnapshot(newItems: <InboxItem>[item])),
          ),
          postponedRepositoryProvider.overrideWithValue(postponed),
        ],
        child: MaterialApp(home: InboxPage(onOpenItem: (_) {})),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey<String>('postpone-post:later')));
    await tester.pumpAndSettle();

    expect(postponed.saved.single.postId, 'later');
    expect(find.text(InboxStrings.emptyNew), findsOneWidget);

    await tester.tap(find.text(InboxStrings.postponed));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey<String>('remove-post:later')));
    await tester.pumpAndSettle();

    expect(postponed.removed.single.postId, 'later');
    expect(find.text(InboxStrings.emptyPostponed), findsOneWidget);
  });
}

final AuthSession _session = AuthSession(
  serverUrl: Uri.parse('https://chat.example.test'),
  userId: 'me',
  username: 'me',
);

Post _reply(String id, String message, {DateTime? sentAt}) => Post(
  id: id,
  rootId: 'root',
  channelId: 'channel',
  author: const PostAuthor(id: 'other', displayName: 'Other'),
  sentAt: sentAt ?? DateTime.utc(2026),
  message: message,
);

ThreadInboxItem _threadWithReplies(List<Post> replies) => ThreadInboxItem(
  thread: FollowedThread(
    root: _post('root', 'Thread root'),
    replyCount: 20,
    lastReplyAt: DateTime.utc(2026, 9, 4),
    lastViewedAt: DateTime.utc(2026),
    unreadReplies: 4,
    unreadMentions: 0,
  ),
  channel: _channel(),
  teamId: 'team',
  latestReplies: replies,
);

List<InboxItem> _items() {
  final InboxPostCandidate channel = _candidate(
    'channel',
    'Channel notification',
    reason: InboxAttentionReason.allMessagesSubscription,
    sentAt: DateTime.utc(2026, 9),
  );
  final InboxPostCandidate mention = _candidate(
    'mention',
    'Please read **this**',
    sentAt: DateTime.utc(2026, 9, 2),
  );
  final InboxPostCandidate group = _candidate(
    'group',
    '@dev-team please review',
    reason: InboxAttentionReason.groupMention,
    groupMentionHandle: '@dev-team',
    sentAt: DateTime.utc(2026, 9, 3),
  );
  final InboxPostCandidate firstDm = _candidate(
    'dm-1',
    'first DM',
    direct: true,
    sentAt: DateTime.utc(2026, 9, 4),
  );
  final InboxPostCandidate secondDm = _candidate(
    'dm-2',
    '**latest DM**',
    direct: true,
    sentAt: DateTime.utc(2026, 9, 5),
  );
  return <InboxItem>[
    ChannelPostInboxItem(candidate: channel),
    ChannelPostInboxItem(candidate: mention),
    ThreadInboxItem(
      thread: FollowedThread(
        root: _post('root', 'thread root', sentAt: DateTime.utc(2026, 9, 3)),
        replyCount: 5,
        lastReplyAt: DateTime.utc(2026, 9, 4),
        lastViewedAt: DateTime.utc(2026, 9, 3),
        unreadReplies: 3,
        unreadMentions: 1,
      ),
      channel: _channel(),
      teamId: 'team',
      unreadMentionDetails: InboxThreadMentionDetails(
        mentionsCurrentUser: true,
        groupMentionHandles: const <String>['@dev-team'],
      ),
    ),
    ChannelPostInboxItem(candidate: group),
    DirectMessageBundleInboxItem(
      channelId: 'dm',
      authorId: 'other',
      automationClass: InboxAutomationClass.person,
      messages: <InboxPostCandidate>[firstDm, secondDm],
    ),
  ];
}

InboxPostCandidate _candidate(
  String id,
  String message, {
  bool direct = false,
  InboxAttentionReason reason = InboxAttentionReason.directMention,
  String? groupMentionHandle,
  DateTime? sentAt,
}) => InboxPostCandidate(
  post: _post(id, message, direct: direct, sentAt: sentAt),
  channel: _channel(direct: direct),
  reason: direct ? InboxAttentionReason.allMessagesSubscription : reason,
  groupMentionHandle: groupMentionHandle,
);

Post _post(
  String id,
  String message, {
  bool direct = false,
  DateTime? sentAt,
}) => Post(
  id: id,
  channelId: direct ? 'dm' : 'channel',
  author: const PostAuthor(id: 'other', displayName: 'Other'),
  sentAt: sentAt ?? DateTime.utc(2026, 9, 4),
  message: message,
);

SidebarChannel _channel({bool direct = false}) => SidebarChannel(
  id: direct ? 'dm' : 'channel',
  teamId: 'team',
  name: direct ? 'dm' : 'channel',
  displayName: direct ? 'Other' : 'Town Square',
  kind: direct ? ChannelKind.directMessage : ChannelKind.publicChannel,
);

final class _InboxRepository extends InboxRepository {
  _InboxRepository(
    this.snapshot, {
    this.realtime = const Stream<InboxRealtimeEvent>.empty(),
  });

  final InboxSnapshot snapshot;
  final Stream<InboxRealtimeEvent> realtime;
  InboxItem? markedRead;

  @override
  Future<InboxSnapshot> load({required AuthSession session}) async => snapshot;

  @override
  Stream<InboxRealtimeEvent> watch({required AuthSession session}) => realtime;

  @override
  Future<void> markRead({
    required AuthSession session,
    required InboxItem item,
  }) async {
    markedRead = item;
  }
}

final class _SequencedInboxRepository extends InboxRepository {
  _SequencedInboxRepository(
    this.results, {
    required this.counters,
    this.realtime = const Stream<InboxRealtimeEvent>.empty(),
  });

  final Stream<InboxRealtimeEvent> realtime;
  @override
  Stream<InboxRealtimeEvent> watch({required AuthSession session}) => realtime;

  final List<Future<InboxSnapshot> Function()> results;
  final InboxCounters counters;
  var loadCalls = 0;

  @override
  Future<InboxCounters> loadCounters({required AuthSession session}) async =>
      counters;

  @override
  Future<InboxSnapshot> load({required AuthSession session}) {
    final Future<InboxSnapshot> Function() result = results[loadCalls];
    loadCalls++;
    return result();
  }

  @override
  Future<void> markRead({
    required AuthSession session,
    required InboxItem item,
  }) async {}
}

final class _PostponedRepository extends PostponedRepository {
  const _PostponedRepository();

  @override
  Future<PostponedReferencesSnapshot> load({
    required AuthSession session,
  }) async => PostponedReferencesSnapshot(const <PostponedReference>[]);

  @override
  Future<void> remove({
    required AuthSession session,
    required List<PostponedReference> references,
  }) async {}

  @override
  Future<void> save({
    required AuthSession session,
    required List<PostponedReference> references,
  }) async {}
}

final class _RecordingPostponedRepository extends PostponedRepository {
  final List<PostponedReference> saved = <PostponedReference>[];
  final List<PostponedReference> removed = <PostponedReference>[];

  @override
  Future<PostponedReferencesSnapshot> load({
    required AuthSession session,
  }) async => PostponedReferencesSnapshot(const <PostponedReference>[]);

  @override
  Future<void> remove({
    required AuthSession session,
    required List<PostponedReference> references,
  }) async => removed.addAll(references);

  @override
  Future<void> save({
    required AuthSession session,
    required List<PostponedReference> references,
  }) async => saved.addAll(references);
}

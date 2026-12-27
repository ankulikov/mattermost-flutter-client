# Inbox and Postponed

Inbox is a network-first attention queue built on top of Mattermost data. It is
separate from the official Mattermost clients and combines unread followed
threads, mentions, eligible channel messages, direct messages, and integration
messages in one destination.

The UI has two queues. `New` is reconstructed from Mattermost REST data and
updated from the active session's realtime stream. `Postponed` stores only
content-free references in Mattermost user preferences. Message text is never
written to preferences or Drift.

## Presentation and ordering

`New` is one flat list. It has no Mentions, Group mentions, Bots and
integrations, Direct Messages, or Threads sections. Items from every source are
interleaved by `lastActivityAt`, newest first; the stable item key breaks equal-time
ties. `Postponed` shows individual saved messages by `postponedAt`, newest
addition first, while each card continues to show the message timestamp.

The latest event is source-specific:

| Item | Latest event | Unread counter |
| --- | --- | --- |
| Followed thread | Date of the last post in the thread | Unread messages in the thread from the CRT projection |
| Direct-message bundle | Date of the latest unread message from that sender in that dialog | Messages in the bundle |
| Channel root | Date of that root post | No aggregate badge; the card represents one message |

Each New item follows the message-search result layout, with more detail:

1. The header is only the channel display name, or `Direct message` for direct
   and group-message dialogs. It does not include `Thread` or a mention reason.
2. The author and message timestamp remain visible as message metadata.
3. A card renders the complete selected post body with the shared
   `MessageContent` read path. It must not fall back to
   plain text, truncate to a fixed number of lines, or implement a smaller
   Inbox-only Markdown dialect.
4. Thread cards with unread mentions show `<count> new mentions` between the
   message and actions, with only the count highlighted using the Updates
   tag styling (`1 new mention` for a single mention). They omit this line when
   there are no unread mentions, and do not show participant avatars or an
   aggregate reply count. Other item types
   retain their Updates block with highlighted values. These lines wrap at
   narrow widths or large text scales.
5. Read and Postpone controls sit in a divided footer inside the same bordered,
   zero-elevation surface as the message. Opening the message area navigates to
   the shared thread, channel, or permalink destination without implicitly
   performing either action.

Postponed cards omit the Updates block, since the original attention reason
does not describe why someone saved a message. New cards retain it.

The rendered post is the root for a thread, the latest unread message for a
direct-message bundle, and the item post for a channel root. Thread cards in
both queues also show their latest three replies beneath the root, ordered by
creation time and then ID, oldest first. A centered `3 recent messages` divider
(using the actual preview count) separates the root from the replies and shares
the thread unread-message divider styling. Reply avatars align with the root
avatar; reply timestamps and text align with the root's
content column. Each reply shows a small author avatar,
a muted timestamp above the message using the Threads relative-time formatter,
and its complete content using the same shared `MessageContent` renderer as
thread replies, including Markdown, emoji, inline images, rich cards, and file
attachments. Relative links and images resolve against the active server.
In New, each preview reply newer than the thread's inclusive last-viewed
boundary has an accessible unread dot at its right edge
when CRT reports unread replies. Read replies, threads awaiting read-count
reconciliation, and Postponed previews omit the dot. Timestamps update once per
minute while previews are mounted; times older than a day use the same date
fallback as Threads. Reply previews preserve whitespace and do not truncate
content. They use the
same card-opening interaction as the root, while links and attachment controls
remain independently actionable. Reply previews do not affect counters or read
boundaries.
Server-provided Markdown and navigation targets keep the shared renderer's
security rules.
Action failures keep useful content visible and expose local failure feedback
instead of replacing the queue.

The Updates block is derived from these presentation fields:

| Source | Updates |
| --- | --- |
| Followed thread | `<count> new mentions` from the CRT unread-mention count, with only the count highlighted; omitted for zero mentions. No participants, aggregate reply count, specific mention labels, or last-reply time. |
| Direct or group-message dialog | `<count> messages since <date of first bundled message>` when the bundle contains more than one message; no Updates block for a single message |
| Current referenceable user-group mention | `@<group slug> mentioned` |
| Direct or keyword mention of the current user | `You mentioned` |
| Channel-wide mention | `@channel mentioned` |
| All-messages subscription | `New post in a channel` |

For channel roots, a current-user mention takes precedence over a matching
referenceable user-group mention. Classification retains the matching
user-group slug through the domain model instead of trying to recover it from
rendered Markdown.

The information needed to build summaries has explicit owners. CRT supplies a
thread's unread-reply count, unread-mention count, participants, last-viewed
boundary, and last-reply timestamp. The mention line uses its CRT count directly,
including in direct and group-message threads; reconstructed mention kinds do
not affect this summary. For threads with unread mentions, the repository applies
the normal mention classifier to preview replies newer than that boundary to
recover personal,
user-group, and channel-wide reasons. Mentions outside the three-reply preview
remain unclassified; reconstructing their kinds never triggers history loading.
The dialog bundle owns its message count and earliest message date; the latest
message remains in the preview. A channel-root candidate owns its classified
attention reason and matching group handle.

## Sources and snapshot construction

| Source | Snapshot | Read action |
| --- | --- | --- |
| Followed thread | Unread CRT threads for each team | Update through the captured reply timestamp and acknowledge the root ID |
| Channel root | Channel/member counters, then unread posts | Acknowledge the exact post ID in the viewed-post preference |
| Direct or group-message root | Dialog counters, then unread posts | Mark the whole dialog read through the channel-view API |
| Postponed item | `postponed_messages` preferences, then posts by ID | No implicit completion |

The repository loads all teams, their channels and memberships, unread followed
threads, postponed preferences, viewed-post preferences, candidate unread
ranges, referenceable user groups, and required authors. It assembles a
complete `InboxSnapshot` before replacing the UI state. Initial failure shows
retry. Manual refresh is available from the header and by pulling down either
Inbox queue. Refresh failure keeps the old snapshot.

The signed-in app owns that snapshot in memory. Startup performs one complete
load, and opening or closing the Inbox destination does not trigger another
load. Until the snapshot completes, account-scoped New and Postponed message
counts from Drift populate the navigation indicator and both tab badges. Every
authoritative load, realtime change, and successful local Inbox action replaces
those two stored integers. No message IDs, bodies, pagination state, or realtime
sequence metadata are persisted with them.

Unread channel requests run in bounded groups of four. Followed threads page by
`before=<root_post_id>` until a page has fewer than 60 items or a cursor repeats.
Every represented thread (including a saved thread) gets one
`GET /posts/{root_id}/thread?perPage=3&direction=up` request, in bounded groups
of four. The client never follows `has_next` for previews or falls back to a
full page. Deleted replies and the root are excluded; authors are hydrated in
bounded ID batches. A preview failure participates in the normal initial-retry
or refresh-with-data failure state. The endpoint parameters follow the
[official API v4 specification](https://github.com/mattermost/mattermost/blob/master/api/v4/source/posts.yaml).

## Eligibility

Direct and group-message roots are Inbox candidates when they are unread.
Ordinary channel roots need either a reconstructed mention reason or an
all-messages subscription. The subscription resolves to true when:

```text
member.mark_unread == all
AND (
  effective(member.desktop, user.desktop) == all
  OR effective(member.push, user.push) == all
)
```

A channel value of `default` inherits the user's setting. Email settings do not
participate because they describe a delivery transport, not the Inbox queue.

The historical classifier recognizes `@username`, an enabled first name,
custom mention keys, current referenceable user groups, `@channel`, and `@all`.
It intentionally omits `@here`: a REST snapshot does not contain the user's
send-time presence. Realtime `posted` events use the server's `mentions` list
when it is available.

System posts, deleted posts, the current user's own posts, and posts with
`silent_notification=true` do not enter `New`. Bot and automation
classification checks `User.is_bot` plus `from_bot`, `from_webhook`, and
`from_plugin` props. Automation status no longer creates a presentation
section; it remains metadata used to avoid combining incompatible dialog
messages.

## Item model and canonicalization

`ThreadInboxItem` uses `thread:<rootPostId>` as its key and represents one
unread followed thread. `ChannelPostInboxItem` uses `post:<postId>` and contains
exactly one non-dialog root. Multiple eligible roots from the same channel are
always separate items. `DirectMessageBundleInboxItem` uses the dialog channel,
author, automation class, and first post to identify unread messages from the
same sender.

Canonicalization runs before presentation:

1. An eligible followed thread claims its root and replies.
2. Remaining direct and group-message roots become dialog candidates and are
   bundled by channel, sender, and automation class.
3. Every remaining non-dialog root becomes its own channel item; roots from one
   channel are never collapsed into a channel bundle.
4. Duplicate post IDs keep the strongest reason: direct, keyword, group,
   channel, then all-messages subscription.
5. Postponed references suppress matching New posts or thread roots.
6. Viewed-post references suppress matching channel and dialog roots from New.
   Followed thread eligibility still comes from CRT.

REST pages and realtime delivery are idempotent by post ID. One thread root may
appear in at most one item. `New` and `Postponed` cannot contain the same post ID
or thread root. A new explicit mention can reactivate a postponed thread and
remove it from the postponed projection.

The item-local counter is the value shown on the card: unread replies for a
thread and bundled unread messages for a dialog. A direct-message bundle
contributes each bundled message to the New tab count, while a thread remains
one communication in that tab count. Only `New` controls the Inbox indicator in
app navigation.

## Done during refresh

Done captures the post IDs or thread reply timestamp represented by the tapped
card. The Inbox immediately hides that content and applies the pending action to
incoming snapshots. A dialog action hides all bundles for that dialog while
pending. A thread with a newer reply remains visible and its Updates block waits for fresh counts.

The signed-in session serializes writes after any active refresh settles,
including when the refresh fails. Channel-root actions save the exact
post ID in the viewed-post preference. Dialog-bundle actions instead call
`POST /channels/members/{user_id}/view` to mark the whole direct or group-message
chat read, without adding any post IDs to `inbox_viewed_posts`. This uses the
server's processing-time boundary, so messages arriving before the request is
processed may also be read. The operation also clears push notifications and
updates the active channel, as specified by the
[official channel-view API](https://github.com/mattermost/mattermost/blob/master/api/v4/source/channels.yaml).
A follow-up refresh reconciles all dialog bundles and messages arriving after
the server boundary; a failed refresh preserves the useful snapshot and exposes
refresh failure. Existing selective-read preferences are cleaned up on a load
that confirms the dialog is read. Thread actions read the
current server boundary, advance it through the captured reply timestamp if
needed, and store the root ID in the viewed-post preference. A follow-up
refresh reconciles thread counters. A failed write restores still-unread
content and reports the failure at the Inbox level.

### Viewed-post storage

Viewed-post state is account-owned remote metadata, separate from Postponed. It
uses one preference per channel:

```json
{
  "user_id": "<current-user-id>",
  "category": "inbox_viewed_posts",
  "name": "<channel-id>",
  "value": "{\"v\":1,\"channel_id\":\"<channel-id>\",\"post_ids\":[\"<post-id>\"]}"
}
```

The preference contains IDs only, never message content. Reads
deduplicate IDs, ignore malformed or mismatched records, and filter only the
matching channel. A merge re-reads the current preference immediately before a
serialized local read-modify-write so concurrent actions in this client do not
lose IDs. Each mutation writes or deletes one channel preference.

Mattermost limits a preference value to 20,000 Unicode code points. The encoded
value must be measured before writing. The client must not silently discard old
IDs because doing so can resurrect messages in Inbox. If the list cannot fit,
the selective Read fails visibly and leaves the item in New until a deliberate
channel-wide view or another product-approved compaction policy is chosen.

## Postponed storage

Postponed uses a different category and a per-item preference, not the
per-channel viewed-post list:

```json
{
  "user_id": "<current-user-id>",
  "category": "postponed_messages",
  "name": "<canonical-post-id>",
  "value": "{\"v\":1,\"post_id\":\"<canonical-post-id>\",\"added_at\":1788432000000,\"kind\":\"post|thread\"}"
}
```

Thread references use the root ID. `target_post_id` may retain the selected
reply while the root remains canonical. Preference writes and deletes use
batches of at most 100.

This per-item format avoids the 20,000-character preference value limit and the
read-modify-write race of one JSON array. Loading deduplicates by canonical ID
and keeps the newest valid timestamp. Malformed preferences are ignored.

Postpone writes the preference before moving an item in the UI. A failed write
leaves the item in `New`. Remove deletes the exact preference; a failed delete
keeps the item in `Postponed`. Opening a postponed item does not remove it. The
user completes it with Remove or Done. For a direct-message bundle, Postpone
stores the latest displayed message only; its other unread messages remain in
New and can therefore coexist with that postponed reference after refresh.

The message context menu can postpone any selected post, including a reply or
a post that was never eligible for `New`. It writes that exact post ID as a
`post` reference, then adds the message to the live Postponed queue. Reloading
the queue hydrates selected replies directly instead of filtering them through
the New-queue root-post eligibility policy. Opening a postponed reply opens its
thread with that reply highlighted.

## Realtime and recovery

The authenticated session owns one WebSocket connection. Inbox subscribes to a
bounded set of post, thread, channel, preference, membership, user, and
referenceable-user-group events for channels in its last REST snapshot. Root
post changes update the volatile snapshot by post ID. Malformed or unsupported
individual events are ignored without declaring the healthy stream invalid.

The loaded viewed-post projection also filters root-post realtime events, so an
edit or duplicate delivery cannot reinsert a locally viewed item. Read and
Postpone mutations serialize against queued realtime changes so their item
counts and single-root/multiple-root decisions cannot be overwritten by an
older local snapshot. Preference changes from another client are reconciled by
the next authoritative REST refresh.

Thread update, follow, and read events request an authoritative refresh because
their WebSocket payloads do not contain the full thread projection needed for
last-event ordering and unread counters. Reply creation, edits (including the
current user's), and deletion for represented threads also request refresh,
so previews update even when no thread aggregate event accompanies an edit.
Deletion backfills from the same three-reply request. Refreshes serialize and
coalesce while busy, retaining the visible cards on load or failure.

Reconnect, an observed sequence gap, or app resume requests an authoritative
REST refresh. The current snapshot stays visible while recovery runs. A newly
accepted foreground post can produce a five-second in-app notification when
the Inbox destination is not already open; initial load, recovery, edits,
deletes, and duplicate delivery do not.

The header shows green for connected, amber for connecting, and red for
disconnected. System push notifications remain outside this feature.

## Known limits

The standard API exposes historical channel-root mention counters but not the
post IDs and reasons behind those counters. The client compares reconstructed
mentions with `mention_count_root` and marks the snapshot incomplete when it
finds fewer. Thread mention kinds outside the three most recent replies, and
presence-dependent historical `@here`, cannot be classified exactly and are
represented by the authoritative CRT unread-mention count. Exact reconstruction
would require a
server extension that returns unread attention post IDs and their reasons.

Mattermost preferences do not provide compare-and-swap semantics. Re-reading
and serializing mutations prevents lost updates inside one client instance, but
two devices can still race while adding viewed post IDs to the same channel
preference. A server-side selective-read primitive or one preference per post
would be needed to eliminate that cross-device race.

Mattermost's thread read endpoint assigns an inclusive millisecond boundary.
Replies that share the cutoff millisecond are treated together. The preflight
read avoids overwriting a newer boundary the client observes. The API offers
no atomic condition for a concurrent boundary change on another device.

An unavailable postponed post currently remains stored on the server but has
no placeholder in the UI. Postponing a followed thread stores the preference,
but the follow-up mark-read and unfollow sequence is still pending.
Incremental realtime handling is strongest for root post changes; REST refresh
remains the authoritative source for followed-thread and preference
reconciliation.

## Relevant code

- `lib/src/features/inbox/`
- `lib/src/data/realtime/session_realtime_service.dart`
- `lib/src/data/realtime/mattermost_websocket_gateway.dart`

import 'package:rooster/client/components/emoticon/emoticon.dart';
import 'package:rooster/client/matrix/components/emoticon/matrix_emoticon.dart';
import 'package:rooster/client/matrix/components/threads/matrix_thread_timeline.dart';
import 'package:rooster/client/matrix/matrix_timeline.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event.dart';
import 'package:rooster/client/timeline.dart';
import 'package:rooster/client/timeline_events/timeline_event_feature_reactions.dart';
import 'package:rooster/utils/emoji/unicode_emoji.dart';

import 'package:matrix/matrix.dart' as matrix;

mixin MatrixTimelineEventReactions on MatrixTimelineEvent
    implements TimelineEventFeatureReactions {
  @override
  bool hasReactions(Timeline timeline) {
    var matrixEvent = event;
    MatrixTimeline tl;

    if (timeline is MatrixThreadTimeline) {
      tl = timeline.mainRoomTimeline;
    } else {
      tl = timeline as MatrixTimeline;
    }

    var mxTimeline = tl.matrixTimeline!;

    return matrixEvent.hasAggregatedEvents(
        mxTimeline, matrix.RelationshipTypes.reaction);
  }

  @override
  Map<Emoticon, Set<String>> getReactions(Timeline timeline) {
    var matrixEvent = event;
    MatrixTimeline tl;

    if (timeline is MatrixThreadTimeline) {
      tl = timeline.mainRoomTimeline;
    } else {
      tl = timeline as MatrixTimeline;
    }
    var mxTimeline = tl.matrixTimeline!;
    if (!matrixEvent.hasAggregatedEvents(
        mxTimeline, matrix.RelationshipTypes.reaction)) return {};

    var reactions = <Emoticon, Set<String>>{};

    var events = matrixEvent
        .aggregatedEvents(mxTimeline, matrix.RelationshipTypes.reaction)
        .toList();

    events.sort((eventA, eventB) =>
        eventA.originServerTs.compareTo(eventB.originServerTs));

    for (var event in events) {
      var emoji = getEmoticonFromReactionEvent(event, mxTimeline);
      if (emoji == null) continue;
      if (!reactions.containsKey(emoji)) reactions[emoji] = {};

      if (reactions.containsKey(emoji)) {
        reactions[emoji]!.add(event.senderId);
      }
    }

    return reactions;
  }

  /// Null for a reaction that says nothing we can draw: anyone in the room
  /// can send one, and it must not break the message it is on.
  Emoticon? getEmoticonFromReactionEvent(
      matrix.Event event, matrix.Timeline timeline) {
    final content = event.content.tryGetMap<String, Object?>("m.relates_to");
    final key = content?.tryGet<String>('key');
    if (content == null || key == null || key.isEmpty) return null;

    if (key.startsWith("mxc://")) {
      final uri = Uri.tryParse(key);
      if (uri == null) return null;
      return MatrixEmoticon(uri, timeline.room.client,
          shortcode: event.content.tryGet("shortcode") ?? "",
          packUsage: EmoticonUsage.all,
          usage: EmoticonUsage.all);
    }

    return UnicodeEmoticon(key, shortcode: content.tryGet<String>('shortcode'));
  }
}

import 'package:rooster/client/matrix/components/gif/matrix_animated_image.dart';
import 'package:rooster/client/matrix/matrix_mxc_image_provider.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_mixin_reactions.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_mixin_related.dart';
import 'package:rooster/client/timeline_events/timeline_event_sticker.dart';
import 'package:flutter/material.dart';

class MatrixTimelineEventSticker extends MatrixTimelineEvent
    with MatrixTimelineEventRelated, MatrixTimelineEventReactions
    implements TimelineEventSticker {
  MatrixTimelineEventSticker(super.event, {required super.client}) {
    String? uri;
    if (event.content.containsKey('url')) {
      uri = event.content['url'] as String;
    } else if (event.content.containsKey('file')) {
      var file = event.content['file'] as Map<String, dynamic>;
      uri = file['url'];
    }
    // The thumbnail level only when the sticker has a thumbnail of its
    // own: without one it would download the same file as the whole
    // sticker, and fail twice as often. Nor when it is animated: its
    // thumbnail is a still.
    stickerImage = MatrixMxcImage(Uri.parse(uri!), client.getMatrixClient(),
        doThumbnail: event.hasThumbnail &&
            event.thumbnailMxcUrl != event.attachmentMxcUrl &&
            !AnimatedImageInfo.isAnimated(event.infoMap,
                mimetype: event.attachmentMimetype),
        thumbnailHeight: 320,
        fullResHeight: 512,
        matrixEvent: event);

    stickerName = event.body;
  }

  @override
  late ImageProvider<Object> stickerImage;

  @override
  late String stickerName;

  @override
  String get plainTextBody => stickerName;
}

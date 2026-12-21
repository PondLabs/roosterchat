// A GIF plays in the chat from its own file, even when the sender gave it a
// (still) thumbnail; a photo with a thumbnail still loads only that.
@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:matrix/matrix.dart' as matrix;
import 'package:rooster/client/attachment.dart';
import 'package:rooster/client/matrix/matrix_mxc_image_provider.dart';
import 'package:rooster/client/matrix/timeline_events/matrix_timeline_event_sticker.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'harness.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(sqfliteFfiInit);

  Map<String, Object?> content(String mimetype) => {
        'msgtype': 'm.image',
        'body': 'picture',
        'url': 'mxc://hs.example/whole',
        'info': {
          'mimetype': mimetype,
          'thumbnail_url': 'mxc://hs.example/still',
          'thumbnail_info': {'mimetype': 'image/jpeg', 'size': 1000},
        },
      };

  test('animated pictures and stickers load their own file, not the still',
      () async {
    final (client, room, _) = await messageTypesRoom('animated_image');
    addTearDown(() => client.getMatrixClient().dispose(closeDatabase: true));

    MatrixMxcImage image(String mimetype) =>
        (convertMessage(room, content(mimetype)).attachments!.single
                as ImageAttachment)
            .image as MatrixMxcImage;
    MatrixMxcImage sticker(String mimetype) => MatrixTimelineEventSticker(
            matrix.Event(
              type: matrix.EventTypes.Sticker,
              eventId: r'$sticker',
              senderId: alice,
              originServerTs: DateTime.fromMillisecondsSinceEpoch(1000),
              content: content(mimetype),
              room: room.matrixRoom,
            ),
            client: client)
        .stickerImage as MatrixMxcImage;

    for (final gif in [image('image/gif'), sticker('image/gif')]) {
      expect(gif.loadThumbnail, isNull);
      expect(gif.autoLoadFullRes, isTrue);
    }
    expect(image('image/jpeg').loadThumbnail, isNotNull);
    expect(image('image/jpeg').autoLoadFullRes, isFalse);
    expect(sticker('image/png').loadThumbnail, isNotNull);
  });
}

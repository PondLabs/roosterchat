import 'package:rooster/client/components/user_color/user_color_component.dart';
import 'package:rooster/client/matrix/matrix_client.dart';
import 'package:rooster/client/matrix/matrix_mxc_image_provider.dart';
import 'package:rooster/client/member.dart';
import 'package:rooster/client/components/petname/petname_component.dart';
import 'package:flutter/material.dart';
import 'package:matrix/matrix.dart' as matrix;

class MatrixMember implements Member {
  matrix.User matrixUser;
  MatrixClient client;

  // Cache MatrixMxcImage per avatarUrl so repeated reads of .avatar do not
  // allocate a new provider and StreamController on every widget build.
  Uri? _cachedAvatarUrl;
  ImageProvider<Object>? _cachedAvatar;

  @override
  ImageProvider<Object>? get avatar {
    final url = matrixUser.avatarUrl;
    if (url == null) {
      _cachedAvatarUrl = null;
      _cachedAvatar = null;
      return null;
    }
    if (_cachedAvatarUrl == url && _cachedAvatar != null) {
      return _cachedAvatar;
    }
    _cachedAvatarUrl = url;
    return _cachedAvatar = MatrixMxcImage(url, client.matrixClient,
        doThumbnail: true,
        autoLoadFullRes: false,
        doFullres: false,
        thumbnailHeight: 86);
  }

  @override
  String? get detail => matrixUser.id.domain;

  /// A nickname for someone else wins over their name. One on ourselves
  /// (possible before nicknames were for other people only) is ignored.
  String get displayName =>
      (identifier == client.matrixClient.userID
          ? null
          : client.getComponent<PetNameComponent>()?.getPetName(identifier)) ??
      matrixUser.calcDisplayname();

  @override
  String get identifier => matrixUser.id;

  @override
  String get userName => matrixUser.id;

  @override
  String? get avatarId => matrixUser.avatarUrl?.toString();

  MatrixMember(this.client, this.matrixUser);

  // Matching color calculation that other clients use. Element, Cinny, Etc.
  // https://github.com/cinnyapp/cinny/blob/dev/src/util/colorMXID.js
  static Color hashColor(String userId) {
    int hash = 0;

    const colors = [
      Color.fromRGBO(54, 139, 214, 1),
      Color.fromRGBO(172, 59, 168, 1),
      Color.fromRGBO(3, 179, 129, 1),
      Color.fromRGBO(230, 79, 122, 1),
      Color.fromRGBO(255, 129, 45, 1),
      Color.fromRGBO(45, 194, 197, 1),
      Color.fromRGBO(92, 86, 245, 1),
      Color.fromRGBO(116, 209, 44, 1),
    ];

    for (int i = 0; i < userId.length; i++) {
      var chr = userId.codeUnitAt(i);
      hash = ((hash << 5) - hash) + chr;
      hash = hash.toSigned(32);
    }

    var index = hash.abs() % 8;

    return colors[index];
  }

  @override
  Color get defaultColor =>
      client.getComponent<UserColorComponent>()?.getColor(identifier) ??
      hashColor(identifier);

  @override
  bool operator ==(Object other) {
    if (other is! MatrixMember) return false;
    if (identical(this, other)) return true;
    return identifier == other.identifier;
  }

  @override
  int get hashCode => identifier.hashCode;
}

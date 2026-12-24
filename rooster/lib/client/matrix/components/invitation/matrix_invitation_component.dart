import 'package:rooster/client/components/component.dart';
import 'package:rooster/client/components/invitation/invitation.dart';
import 'package:rooster/client/components/invitation/invitation_component.dart';
import 'package:rooster/client/components/profile/profile_component.dart';
import 'package:rooster/client/matrix/components/history_sharing/matrix_history_sharing.dart';
import 'package:rooster/client/matrix/components/profile/matrix_profile_component.dart';
import 'package:rooster/client/matrix/components/reporting/matrix_ignored_users.dart';
import 'package:rooster/client/matrix/matrix_client.dart';
import 'package:rooster/client/matrix/matrix_mxc_image_provider.dart';
import 'package:rooster/client/matrix/matrix_peer.dart';
import 'package:rooster/client/matrix/matrix_room.dart';
import 'package:rooster/debug/log.dart';
import 'package:rooster/utils/notifying_list.dart';
import 'package:matrix/matrix.dart' as matrix;

class MatrixInvitationComponent
    implements InvitationComponent<MatrixClient>, NeedsPostLoginInit {
  @override
  final MatrixClient client;

  @override
  NotifyingList<Invitation> invitations = NotifyingList.empty(growable: true);

  MatrixInvitationComponent(this.client);

  @override
  Future<void> acceptInvitation(Invitation invitation) async {
    var mx = client.getMatrixClient();
    await mx.joinRoom(invitation.roomId);
    invitations.remove(invitation);
  }

  @override
  Future<void> rejectInvitation(Invitation invitation) async {
    var mx = client.getMatrixClient();
    await mx.leaveRoom(invitation.roomId);
    invitations.remove(invitation);
  }

  @override
  void postLoginInit() {
    Log.i("Loading invite list!");
    _updateInviteList();

    client.onSync.listen((_) => _updateInviteList());
    // An invite from someone ignored goes, and comes back when unignored.
    MatrixIgnoredUsers.of(client.getMatrixClient())
        .onChanged
        .listen((_) => _updateInviteList());
  }

  void _updateInviteList() async {
    var mx = client.getMatrixClient();
    var ignored = MatrixIgnoredUsers.of(mx);
    var invitedRooms =
        mx.rooms.where((element) => element.membership.isInvite).toList();

    // Also gone: one taken back, or answered from another device. It stayed
    // in the list, and declining it there failed.
    invitations.removeWhere((i) =>
        ignored.isIgnored(i.senderId) ||
        !invitedRooms.any((room) => room.id == i.roomId));

    for (var room in invitedRooms) {
      if (invitations
          .where((element) => element.roomId == room.id)
          .isNotEmpty) {
        continue;
      }

      var state = room.states[matrix.EventTypes.RoomMember]?[mx.userID];
      var sender = state?.senderId;
      if (ignored.isIgnored(sender)) continue;

      var avatar =
          room.avatar != null ? MatrixMxcImage(room.avatar!, mx) : null;

      var entry = Invitation(
          roomId: room.id,
          avatar: avatar,
          senderId: sender,
          color: MatrixPeer.hashColor(room.id),
          displayName:
              room.getLocalizedDisplayname(const RoomNameLocalizations()));

      invitations.add(entry);
    }
  }

  @override
  Future<void> inviteUserToRoom(
      {required String userId, required String roomId}) {
    var mx = client.getMatrixClient();
    // Shares the room's encrypted history when its settings say so.
    return MatrixHistorySharing.invite(mx, roomId, userId);
  }

  @override
  Future<List<Profile>> searchUsers(String term) async {
    var mx = client.getMatrixClient();
    var result = await mx.searchUserDirectory(term);

    var finalResult =
        result.results.map((e) => MatrixProfile(client, e)).toList();
    if (term.isValidMatrixId && !finalResult.any((i) => i.identifier == term)) {
      finalResult = [
        MatrixProfile(
            client, matrix.Profile(userId: term, displayName: term.localpart)),
        ...finalResult
      ];
    }

    return finalResult;
  }

  @override
  bool get allowInvitations {
    var mx = client.getMatrixClient();
    var data = mx.accountData["m.invite_permission_config"];

    return data?.content["default_action"] == "block" ? false : true;
  }

  @override
  Future<void> setInvitationsAllowed(bool allowed) async {
    var mx = client.getMatrixClient();

    Map<String, Object?> content = allowed
        ? {}
        : {
            "default_action": "block",
          };

    await mx.setAccountData(mx.userID!, "m.invite_permission_config", content);

    mx.accountData["m.invite_permission_config"] =
        matrix.BasicEvent(type: "m.invite_permission_config", content: content);
  }
}

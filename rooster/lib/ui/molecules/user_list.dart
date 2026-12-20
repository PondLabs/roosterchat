import 'dart:math';

import 'package:rooster/client/client.dart';
import 'package:rooster/client/components/direct_messages/direct_message_component.dart';
import 'package:rooster/client/matrix/components/moderation/matrix_room_moderation.dart';
import 'package:rooster/client/matrix/matrix_room.dart';
import 'package:rooster/client/member.dart';
import 'package:rooster/client/role.dart';
import 'package:rooster/config/layout_config.dart';
import 'package:rooster/ui/atoms/adaptive_context_menu.dart';
import 'package:rooster/ui/atoms/role_view.dart';
import 'package:rooster/ui/atoms/shimmer_loading.dart';
import 'package:rooster/ui/molecules/profile/e2ee_trust.dart';
import 'package:rooster/ui/molecules/user_panel.dart';
import 'package:rooster/ui/navigation/adaptive_dialog.dart';
import 'package:rooster/ui/organisms/moderation/moderation_reason_dialog.dart';
import 'package:rooster/ui/organisms/user_profile/user_profile.dart';
import 'package:rooster/utils/error_utils.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'package:tiamat/tiamat.dart' as tiamat;
import '../../client/room.dart';

class RoomMemberList extends StatefulWidget {
  const RoomMemberList(this.room, {super.key});
  final Room room;

  @override
  State<RoomMemberList> createState() => _RoomMemberListState();

  static String get promptProfileSetRole => Intl.message("Set Role",
      name: "promptProfileSetRole",
      desc: "Entry in a room member's menu (in the member list or on a "
          "message's avatar): gives them a role");

  static String labelProfilePickRoleFor(String user) =>
      Intl.message("Pick Role for $user",
          name: "labelProfilePickRoleFor",
          args: [user],
          desc: "Title of the list of roles to give a room member, with the "
              "member's name");

  static String get promptProfileKick => Intl.message("Kick",
      name: "promptProfileKick",
      desc: "Entry in a room member's menu: removes them from the room");

  static String messageProfileKickConfirmation(String user) =>
      Intl.message("Are you sure you want to kick $user from the room?",
          name: "messageProfileKickConfirmation",
          args: [user],
          desc: "Asked before removing a member from the room, with the "
              "member's name");

  static String get promptProfileBan => Intl.message("Ban",
      name: "promptProfileBan",
      desc: "Entry in a room member's menu: removes them from the room for "
          "good");

  static String messageProfileBanConfirmation(String user) =>
      Intl.message("Are you sure you want to ban $user from the room?",
          name: "messageProfileBanConfirmation",
          args: [user],
          desc: "Asked before banning a member from the room, with the "
              "member's name");

  static String promptChatMembersShowMore(int howMany) => Intl.plural(howMany,
      one: "+1 More",
      other: "+$howMany More",
      name: "promptChatMembersShowMore",
      args: [howMany],
      desc: "Button at the end of a long member list that shows more of it, "
          "with how many members are not shown yet");

  static AdaptiveContextMenu userContextMenu(BuildContext context,
      {required String userId,
      required String userDisplayName,
      required Room room,
      required Widget child,
      required bool isSelf,
      Function? onUserKicked,
      Function? onUserBanned,
      Function? onUserRoleChanged}) {
    return AdaptiveContextMenu(
      items: userContextMenuItems(context,
          userId: userId,
          userDisplayName: userDisplayName,
          room: room,
          isSelf: isSelf,
          onUserKicked: onUserKicked,
          onUserBanned: onUserBanned,
          onUserRoleChanged: onUserRoleChanged),
      child: child,
    );
  }

  /// A member's role, kick and ban, as far as we may change them.
  static List<tiamat.ContextMenuItem> userContextMenuItems(BuildContext context,
      {required String userId,
      required String userDisplayName,
      required Room room,
      required bool isSelf,
      Function? onUserKicked,
      Function? onUserBanned,
      Function? onUserRoleChanged}) {
    return [
      if (room.permissions.canChangeRoles)
        tiamat.ContextMenuItem(
            text: promptProfileSetRole,
            icon: Icons.shield,
            onPressed: () async {
              ErrorUtils.tryRun(context, () async {
                var role = await AdaptiveDialog.pickOne(
                  context,
                  title: labelProfilePickRoleFor(userDisplayName),
                  items: room.availableRoles,
                  itemBuilder: (context, item, callback) {
                    return SizedBox(
                      height: 50,
                      child: tiamat.TextButton(
                        item.name,
                        icon: item.icon,
                        onTap: callback,
                      ),
                    );
                  },
                );

                if (role != null) {
                  await room.setMemberRole(userId, role);
                  onUserRoleChanged?.call();
                }
              });
            }),
      if (room.permissions.canKick && !isSelf)
        tiamat.ContextMenuItem(
            text: promptProfileKick,
            icon: Icons.subdirectory_arrow_left_rounded,
            color: ColorScheme.of(context).error,
            onPressed: () async {
              if (await ModerationReasonDialog.confirmAndRun(context,
                  title: promptProfileKick,
                  prompt: messageProfileKickConfirmation(userDisplayName),
                  confirmText: promptProfileKick,
                  action: (reason) => room is MatrixRoom
                      ? MatrixRoomModeration(room.matrixRoom)
                          .kick(userId, reason: reason)
                      : room.kickUser(userId))) {
                onUserKicked?.call();
              }
            }),
      if (room.permissions.canBan && !isSelf)
        tiamat.ContextMenuItem(
            text: promptProfileBan,
            icon: Icons.shield,
            color: ColorScheme.of(context).error,
            onPressed: () async {
              if (await ModerationReasonDialog.confirmAndRun(context,
                  title: promptProfileBan,
                  prompt: messageProfileBanConfirmation(userDisplayName),
                  confirmText: promptProfileBan,
                  action: (reason) => room is MatrixRoom
                      ? MatrixRoomModeration(room.matrixRoom)
                          .ban(userId, reason: reason)
                      : room.banUser(userId))) {
                onUserBanned?.call();
              }
            }),
    ];
  }
}

class _RoomMemberListState extends State<RoomMemberList> {
  late List<Member> roomMembers;
  List<(Member, Role)>? importantMembers;
  bool loadingMoreMembers = false;
  bool isDirectMessageRoom = false;

  DirectMessagesComponent? directMessages;

  int limit = 100;

  @override
  void initState() {
    getInitialUsers();
    isDirectMessageRoom = widget.room.client
            .getComponent<DirectMessagesComponent>()
            ?.isRoomDirectMessage(widget.room) ??
        false;

    if (!widget.room.isMembersListComplete) {
      loadAllUsers();
    }

    super.initState();
  }

  void getInitialUsers() {
    var users = widget.room.membersList();
    var important = widget.room.importantMembers();
    final importantIds = {for (final i in important) i.$1.identifier};

    users.removeWhere((element) => importantIds.contains(element.identifier));

    roomMembers = users;
    importantMembers = important;
  }

  Future<void> loadAllUsers() async {
    setState(() {
      loadingMoreMembers = true;
    });

    var users = await widget.room.fetchMembersList();
    if (!mounted) return;
    var important = widget.room.importantMembers();
    final importantIds = {for (final i in important) i.$1.identifier};

    users.removeWhere((element) => importantIds.contains(element.identifier));

    setState(() {
      roomMembers = users;
      loadingMoreMembers = false;
      importantMembers = important;
    });
  }

  int getLimitedDisplayListCount() {
    var count = roomMembers.length;
    count = min(count, limit);

    if (importantMembers != null) {
      count += importantMembers!.length;
    }
    return count;
  }

  int getListCount() {
    var count = roomMembers.length;

    if (importantMembers != null) {
      count += importantMembers!.length;
    }
    return count;
  }

  Member getDisplayUser(int index) {
    if (importantMembers == null || importantMembers!.isEmpty) {
      return roomMembers[index];
    }

    if (index < importantMembers!.length) {
      return importantMembers![index].$1;
    } else {
      return roomMembers[index - importantMembers!.length];
    }
  }

  Role? getDisplayRole(int index) {
    if (isDirectMessageRoom) {
      return null;
    }

    if (index == importantMembers?.length) {
      var user = getDisplayUser(index);
      return widget.room.getMemberRole(user.identifier);
    }

    if (importantMembers != null && index < importantMembers!.length) {
      var role = importantMembers![index].$2;

      if (index == 0) {
        return role;
      }

      var prevRole = importantMembers![index - 1].$2;

      if (prevRole != role) {
        return role;
      }
    }

    return null;
  }

  @override
  Widget build(BuildContext context) {
    var itemCount = getLimitedDisplayListCount();

    return ListView.builder(
      padding: EdgeInsets.all(0),
      itemBuilder: (context, index) {
        if (index < itemCount) {
          var member = getDisplayUser(index);
          Widget result = UserPanel(
            key: ValueKey("room-user-list-user-${member.identifier}"),
            client: widget.room.client,
            initialMember: member,
            contextRoom: widget.room,
            userId: member.identifier,
          );

          // Each other member's encryption shield, in an encrypted room.
          final room = widget.room;
          if (room is MatrixRoom &&
              room.isE2EE &&
              member.identifier != room.matrixRoom.client.userID) {
            result = Row(children: [
              Expanded(child: result),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 0, 8, 0),
                child: UserE2eeTrustShield(
                  key: ValueKey("room-user-list-trust-${member.identifier}"),
                  client: room.matrixRoom.client,
                  userId: member.identifier,
                ),
              ),
            ]);
          }

          if (isDirectMessageRoom) {
            if (member.identifier == widget.room.client.self?.identifier)
              return SizedBox(
                height: 0,
              );
            result = Padding(
              padding: const EdgeInsets.fromLTRB(0, 0, 0, 8),
              child: UserProfile(
                maxBioHeight: double.infinity,
                doSafeArea: false,
                key: ValueKey("room-user-list-user-${member.identifier}"),
                userId: member.identifier,
                bannerHeight: MediaQuery.sizeOf(context).mobile ? 200 : 120,
                client: widget.room.client,
                showMessageButton: false,
              ),
            );
          }

          result = RoomMemberList.userContextMenu(context,
              userId: member.identifier,
              room: widget.room,
              userDisplayName: member.displayName,
              isSelf: member.identifier == widget.room.client.self!.identifier,
              child: result,
              onUserBanned: () => roomMembers
                  .removeWhere((i) => i.identifier == member.identifier),
              onUserKicked: () => roomMembers
                  .removeWhere((i) => i.identifier == member.identifier),
              onUserRoleChanged: () => loadAllUsers());

          var role = getDisplayRole(index);
          if (role != null) {
            result = Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [RoleView(name: role.name, icon: role.icon), result],
            );
          }

          return result;
        }

        if (loadingMoreMembers && index == itemCount) {
          return buildLoadingDisplay();
        }

        var limitedCount = getLimitedDisplayListCount();
        var listCount = getListCount();
        if (index == limitedCount && limitedCount != listCount) {
          var diff = listCount - limitedCount;
          return Padding(
            padding: const EdgeInsets.all(8.0),
            child: tiamat.Button.secondary(
              text: RoomMemberList.promptChatMembersShowMore(diff),
              onTap: () => setState(() {
                limit += 50;
              }),
            ),
          );
        }

        return null;
      },
    );
  }

  Widget buildLoadingDisplay() {
    return Shimmer(
      linearGradient: Shimmer.harshGradient,
      child: Column(
        children: [
          for (var i = 0; i < 15; i++)
            Padding(
              padding: const EdgeInsets.fromLTRB(0, 2, 0, 2),
              child: UserPanelView(
                displayName: "$i",
                shimmer: true,
                random: Random(i).nextDouble(),
              ),
            )
        ],
      ),
    );
  }
}

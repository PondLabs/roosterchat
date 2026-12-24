import 'dart:async';

import 'package:intl/intl.dart';
import 'package:rooster/client/alert.dart';
import 'package:rooster/client/call_manager.dart';
import 'package:rooster/client/client.dart';
import 'package:rooster/client/components/direct_messages/direct_message_aggregator.dart';
import 'package:rooster/debug/log.dart';
import 'package:rooster/client/components/direct_messages/direct_message_component.dart';
import 'package:rooster/client/matrix/matrix_client.dart';
import 'package:rooster/client/stale_info.dart';
import 'package:rooster/client/tasks/client_connection_status_task.dart';
import 'package:rooster/main.dart';
import 'package:rooster/utils/notifying_list.dart';

class ClientManager {
  final Map<String, Client> _clients = {};

  final NotifyingList<Room> _rooms = NotifyingList.empty(growable: true);

  final NotifyingList<Space> _spaces = NotifyingList.empty(growable: true);

  final AlertManager alertManager = AlertManager();
  late CallManager callManager;

  late final DirectMessagesAggregator directMessages;

  ClientManager() {
    directMessages = DirectMessagesAggregator(this);
    callManager = CallManager(this);
  }

  NotifyingList<Room> get rooms => _rooms;

  List<Room> singleRooms({Client? filterClient}) {
    var result = <Room>[];
    for (var client in clients) {
      if (filterClient != null && client != filterClient) {
        continue;
      }

      var dmComp = client.getComponent<DirectMessagesComponent>();
      final roomsInSpaces = <String>{};
      for (final space in client.spaces) {
        for (final r in space.rooms) {
          roomsInSpaces.add(r.identifier);
        }
      }

      for (var room in client.rooms) {
        if (dmComp != null && dmComp.isRoomDirectMessage(room)) {
          continue;
        }
        if (roomsInSpaces.contains(room.identifier)) {
          continue;
        }
        result.add(room);
      }
    }

    return result;
  }

  List<Space> get spaces => _spaces;

  final NotifyingList<Client> _clientsList =
      NotifyingList.empty(growable: true);
  final Map<Client, List<StreamSubscription>> _clientSubscriptions = {};

  NotifyingList<Client> get clients => _clientsList;

  late StreamController<void> onSync = StreamController.broadcast();

  Stream<Room> get onRoomAdded => _rooms.onAdd;

  Stream<Room> get onRoomRemoved => _rooms.onRemove;

  Stream<Space> get onSpaceAdded => _spaces.onAdd;

  Stream<Space> get onSpaceRemoved => _spaces.onRemove;

  late StreamController<int> onClientAdded = StreamController.broadcast();

  late StreamController<StalePeerInfo> onClientRemoved =
      StreamController.broadcast();

  late StreamController<Space> onSpaceUpdated = StreamController.broadcast();
  late StreamController<Space> onSpaceChildUpdated =
      StreamController.broadcast();

  late StreamController<Room> onRoomUpdated = StreamController.broadcast();

  late StreamController<Room> onDirectMessageRoomUpdated =
      StreamController.broadcast();

  // int get directMessagesNotificationCount => directMessages.fold(
  //     0,
  //     (previousValue, element) =>
  //         previousValue + element.displayNotificationCount);

  static Future<ClientManager> init({bool isBackgroundService = false}) async {
    final newClientManager = ClientManager();

    await Future.wait([
      MatrixClient.loadFromDB(newClientManager,
          isBackgroundService: isBackgroundService),
    ]);

    return newClientManager;
  }

  void addClient(Client client) {
    try {
      _clients[client.identifier] = client;

      _clientsList.add(client);

      for (final e in client.rooms) {
        _onClientAddedRoom(client, e);
      }

      for (final e in client.spaces) {
        _addSpace(client, e);
      }

      _clientSubscriptions[client] = [
        client.onSync.listen((_) => _synced()),
        client.onRoomAdded.listen((room) => _onClientAddedRoom(client, room)),
        client.onRoomRemoved
            .listen((room) => _onClientRemovedRoom(client, room)),
        client.onSpaceAdded.listen((space) => _addSpace(client, space)),
        client.onSpaceRemoved
            .listen((space) => _onClientRemovedSpace(client, space)),
        client.connectionStatusChanged.stream
            .listen((event) => _onClientConnectionStatusChanged(client, event)),
        if (client case final EndableSession session)
          session.onSessionEnded.listen((_) => _onSessionEnded(client)),
      ];

      onClientAdded.add(_clients.length - 1);
    } catch (error, trace) {
      // A room or space that would not add left the account half
      // registered, with no subscriptions and no onClientAdded, and the
      // reason nowhere.
      Log.onError(error, trace,
          content: "Could not register the account ${client.identifier}");
    }
  }

  void _onClientConnectionStatusChanged(
      Client client, ClientConnectionStatusUpdate status) {
    if (status.status == ClientConnectionStatus.connected) {
      return;
    }

    if (backgroundTaskManager.tasks
        .whereType<ClientConnectionStatusTask>()
        .where((element) => element.client == client)
        .isEmpty) {
      backgroundTaskManager.addTask(ClientConnectionStatusTask(client, status));
    }
  }

  void _onClientAddedRoom(Client client, Room room) {
    rooms.add(room);
    room.onUpdate.listen((_) => roomUpdated(room));
  }

  void _onClientRemovedRoom(Client client, Room room) {
    _rooms.remove(room);
  }

  void _onClientRemovedSpace(Client client, Space space) {
    _spaces.remove(space);
  }

  void _addSpace(Client client, Space space) {
    space.onUpdate.listen((_) => spaceUpdated(space));
    space.onChildRoomUpdated.listen((_) => spaceChildUpdated(space));
    // A channel put in the space, or taken out of it.
    space.onRoomAdded.listen((_) => spaceChildUpdated(space));
    space.onRoomRemoved.listen((_) => spaceChildUpdated(space));
    spaces.add(space);
  }

  void spaceUpdated(Space space) {
    onSpaceUpdated.add(space);
  }

  void spaceChildUpdated(Space space) {
    onSpaceChildUpdated.add(space);
  }

  void roomUpdated(Room room) {
    onRoomUpdated.add(room);
  }

  void directMessageRoomUpdated(Room room) {
    onDirectMessageRoomUpdated.add(room);
  }

  static String get labelAppAccountSignedOut => Intl.message("Signed out",
      name: "labelAppAccountSignedOut",
      desc: "Title of the alert on the Home screen when the server ended an "
          "account's session on this device");

  static String messageAppAccountSignedOut(String account) => Intl.message(
      "The server signed $account out of this device. Sign in again to use "
      "it here.",
      name: "messageAppAccountSignedOut",
      args: [account],
      desc: "Alert on the Home screen when the server ended an account's "
          "session on this device (signed out from another device, for "
          "example); account is the account's full id");

  /// The server ended the session: this device was signed out from another
  /// one, or the account is gone. What the app held of it goes as in a
  /// logout; it used to stay on screen, every action on it failing.
  void _onSessionEnded(Client client) {
    if (!_clientsList.contains(client)) return;
    final account = client.self?.identifier ?? client.identifier;
    unawaited(_hangUpCallsOf(client));
    _forgetRooms(client);
    _forgetClient(client);
    alertManager.addAlert(Alert(
      AlertType.warning,
      titleGetter: () => labelAppAccountSignedOut,
      messageGetter: () => messageAppAccountSignedOut(account),
    ));
  }

  Future<void> logoutClient(Client client) async {
    // While we still can: the call goes on otherwise, microphone and all, on
    // an account that is not here any more.
    await _hangUpCallsOf(client);
    _forgetRooms(client);
    try {
      await client.logout();
    } finally {
      // Offline the server cannot be told, but nothing of the account is left
      // here either way.
      _forgetClient(client);
    }
  }

  Future<void> _hangUpCallsOf(Client client) async {
    final calls = callManager.currentSessions
        .where((session) => session.client == client)
        .toList();
    await Future.wait(calls.map((session) async {
      try {
        await session.hangUpCall().timeout(const Duration(seconds: 5));
      } catch (e, s) {
        Log.onError(e, s, content: "Could not hang up an account's call");
      }
    }));
  }

  void _forgetClient(Client client) {
    final index = _clientsList.indexOf(client);
    if (index == -1) return;
    final info = StalePeerInfo(
        index: index,
        displayName: client.self?.displayName ?? client.identifier,
        identifier: client.self?.identifier ?? client.identifier,
        avatar: client.self?.avatar);
    _clients.remove(client.identifier);
    _clientsList.removeAt(index);
    onClientRemoved.add(info);
  }

  void _forgetRooms(Client client) {
    var subs = _clientSubscriptions[client];
    if (subs != null) {
      for (var sub in subs) {
        sub.cancel();
      }
      _clientSubscriptions.remove(client);
    }

    for (int i = rooms.length - 1; i >= 0; i--) {
      if (rooms[i].client == client) {
        rooms.removeAt(i);
      }
    }

    for (int i = spaces.length - 1; i >= 0; i--) {
      if (spaces[i].client == client) {
        spaces.removeAt(i);
      }
    }
  }

  void removeClient(Client client) {
    if (_clients.containsKey(client.identifier)) {
      _clients.remove(client.identifier);
    }

    if (_clientsList.contains(client)) {
      _clientsList.remove(client);
    }
  }

  bool isLoggedIn() {
    return _clients.values.any((element) => element.isLoggedIn());
  }

  Future<void> close({bool closeDatabases = true}) async {
    for (var subs in _clientSubscriptions.values) {
      for (var sub in subs) {
        sub.cancel();
      }
    }
    _clientSubscriptions.clear();

    // Native players hold audio devices, and nothing else owns them
    callManager.dispose();

    // One account failing to close must not take the others down with it
    await Future.wait(_clients.values.map((client) async {
      try {
        await client.close(closeDatabase: closeDatabases);
      } catch (e, s) {
        Log.onError(e, s, content: "Failed to close client");
      }
    }));
  }

  void _synced() {
    onSync.add(null);
  }

  Client? getClient(String identifier) {
    var search = clients.where((element) => element.identifier == identifier);
    if (search.isNotEmpty) return search.first;
    return null;
  }
}

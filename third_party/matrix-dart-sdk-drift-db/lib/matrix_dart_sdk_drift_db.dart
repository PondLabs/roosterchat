// ignore_for_file: avoid_print, depend_on_referenced_packages, implementation_imports

library matrix_dart_sdk_drift_db;

import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';
import 'package:matrix/encryption/utils/olm_session.dart';
import 'package:matrix/encryption/utils/outbound_group_session.dart';
import 'package:matrix/encryption/utils/ssss_cache.dart';
import 'package:matrix/encryption/utils/stored_inbound_group_session.dart';
import 'package:matrix/matrix.dart';
import 'package:matrix/src/utils/queued_to_device_event.dart';
import 'package:matrix_dart_sdk_drift_db/database.dart';

typedef DatabaseBenchmarkFunction = Future<T> Function<T>(
  String name,
  Future<T> Function() func, [
  int? itemCount,
]);

class MatrixSdkDriftDatabase implements DatabaseApi {
  @override
  int get maxFileSize => 0;

  @override
  bool get supportsFileStoring => false;

  MatrixSdkDriftDBImplementation db;

  String clientName;

  MatrixSdkDriftDatabase._(this.db, this.clientName,
      {this.benchmarkRunner = _benchmark});

  DatabaseBenchmarkFunction benchmarkRunner;

  // ROOSTER: transaction-scoped cache for timeline_fragment_data so syncing a
  // batch of events into a room does not decode/encode the full JSON array on
  // every single event.
  int _txDepth = 0;
  final Map<(String, bool), List<String>?> _txFragments = {};
  final Map<(String, bool), Set<String>> _txFragmentSets = {};
  final Set<(String, bool)> _txDirtyFragments = {};

  Future<List<String>?> _loadFragments(String roomId, bool sending) async {
    if (_txDepth > 0) {
      final key = (roomId, sending);
      if (_txFragments.containsKey(key)) {
        return _txFragments[key];
      }
      final row = await (db.select(db.timelineFragmentData)
            ..where((tbl) =>
                tbl.roomId.equals(roomId) & tbl.sending.equals(sending))
            ..limit(1))
          .getSingleOrNull();
      final list = row == null
          ? null
          : List<String>.from(jsonDecode(row.fragmentsList) as List);
      _txFragments[key] = list;
      if (list != null) {
        _txFragmentSets[key] = Set<String>.from(list);
      }
      return list;
    }
    final row = await (db.select(db.timelineFragmentData)
          ..where(
              (tbl) => tbl.roomId.equals(roomId) & tbl.sending.equals(sending))
          ..limit(1))
        .getSingleOrNull();
    return row == null
        ? null
        : List<String>.from(jsonDecode(row.fragmentsList) as List);
  }

  Future<void> _saveFragments(
      String roomId, bool sending, List<String> fragments) async {
    if (_txDepth > 0) {
      final key = (roomId, sending);
      _txFragments[key] = fragments;
      _txDirtyFragments.add(key);
      return;
    }
    await db.into(db.timelineFragmentData).insertOnConflictUpdate(
          TimelineFragmentDataCompanion.insert(
            roomId: roomId,
            sending: sending,
            fragmentsList: jsonEncode(fragments),
          ),
        );
  }

  Future<void> _flushDirtyFragments() async {
    if (_txDirtyFragments.isEmpty) return;
    final keys = _txDirtyFragments.toList();
    _txDirtyFragments.clear();
    for (final key in keys) {
      final list = _txFragments[key];
      if (list == null) continue;
      await db.into(db.timelineFragmentData).insertOnConflictUpdate(
            TimelineFragmentDataCompanion.insert(
              roomId: key.$1,
              sending: key.$2,
              fragmentsList: jsonEncode(list),
            ),
          );
    }
  }

  void _invalidateRoomFragments(String roomId) {
    if (_txDepth == 0) return;
    for (final sending in const [false, true]) {
      final key = (roomId, sending);
      _txFragments.remove(key);
      _txFragmentSets.remove(key);
      _txDirtyFragments.remove(key);
    }
  }

  static Future<T> _benchmark<T>(
    String name,
    Future<T> Function() func, [
    int? itemCount,
  ]) {
    return func();
  }

  Future<T> runBenchmarked<T>(
    String name,
    Future<T> Function() func, [
    int? itemCount,
  ]) {
    return benchmarkRunner(
        "(${clientName.substring(0, 4)}) - $name", func, itemCount);
  }

  static Future<MatrixSdkDriftDatabase> init(
      QueryExecutor executor, String clientName,
      {DatabaseBenchmarkFunction benchmark = _benchmark}) async {
    return MatrixSdkDriftDatabase._(
        MatrixSdkDriftDBImplementation(executor), clientName,
        benchmarkRunner: benchmark);
  }

  @override
  Future<void> addSeenDeviceId(
      String userId, String deviceId, String publicKeys) {
    return runBenchmarked("Add Seen Device ID", () {
      return db.into(db.seenDeviceId).insertOnConflictUpdate(
          SeenDeviceIdCompanion.insert(
              userId: userId, deviceId: deviceId, publicKeys: publicKeys));
    });
  }

  @override
  Future<void> addSeenPublicKey(String publicKey, String deviceId) {
    return runBenchmarked("Add Seen Public Key", () {
      return db.into(db.seenPublicKey).insertOnConflictUpdate(
          SeenPublicKeyCompanion.insert(
              publicKey: publicKey, deviceId: deviceId));
    });
  }

  @override
  Future<void> clear() async {
    return runBenchmarked("Clear", () async {
      await db.customStatement('PRAGMA foreign_keys = OFF');
      try {
        await transaction(() async {
          // ROOSTER: drop any buffered fragments when clearing the database.
          _txFragments.clear();
          _txFragmentSets.clear();
          _txDirtyFragments.clear();
          for (final table in db.allTables) {
            await db.delete(table).go();
          }
        });
      } finally {
        await db.customStatement('PRAGMA foreign_keys = ON');
      }
    });
  }

  @override
  Future<void> clearCache() async {
    await db.delete(db.customCacheData).go();
    await db.delete(db.cachedProfileData).go();
  }

  @override
  Future clearSSSSCache() {
    return runBenchmarked("Clear SSSS Cache", () {
      return db.delete(db.sSSSCacheData).go();
    });
  }

  @override
  Future close() {
    return db.close();
  }

  @override
  Future<void> delete() async {
    await clear();
    await db.close();

    //TODO: Actually delete the file
  }

  @override
  Future deleteFromToDeviceQueue(int id) async {
    return runBenchmarked("Delete from To Device Queue", () {
      // ROOSTER: single statement needs no extra SAVEPOINT/transaction wrapper.
      return (db.delete(db.toDeviceQueue)..where((t) => t.id.equals(id))).go();
    });
  }

  @override
  Future deleteOldFiles(int savedAt) async {
    return null;
  }

  @override
  Future<void> deleteTimelineForRoom(String roomId) {
    return runBenchmarked("Delete timeline for room", () {
      // ROOSTER: drop any buffered fragments for this room.
      _invalidateRoomFragments(roomId);
      return (db.delete(db.timelineFragmentData)
            ..where((tbl) => tbl.roomId.equals(roomId)))
          .go();
    });
  }

  @override
  Future<String?> deviceIdSeen(userId, deviceId) async {
    return runBenchmarked("Get Device Id Seen", () async {
      return (await (db.select(db.seenDeviceId)
                ..where((tbl) =>
                    tbl.userId.equals(userId) & tbl.deviceId.equals(deviceId)))
              .getSingleOrNull())
          ?.publicKeys;
    });
  }

  @override
  Future<String> exportDump() {
    // TODO: implement exportDump
    throw UnimplementedError();
  }

  @override
  Future<void> forgetRoom(String roomId) async {
    return runBenchmarked("Forget Room", () async {
      await db.transaction(() async {
        // ROOSTER: invalidate any buffered fragments for this room.
        _invalidateRoomFragments(roomId);
        await (db.delete(db.eventData)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .go();

        await (db.delete(db.preloadRoomState)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .go();

        await (db.delete(db.nonPreloadRoomState)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .go();

        await (db.delete(db.roomMembers)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .go();

        await (db.delete(db.roomAccountData)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .go();

        await (db.delete(db.roomData)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .go();

        await (db.delete(db.readReceiptStateData)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .go();
      });
    });
  }

  @override
  Future<Map<String, BasicEvent>> getAccountData() async {
    return runBenchmarked("Get account data", () async {
      final result = <String, BasicEvent>{};

      await db.transaction(() async {
        var data = await db.select(db.accountData).get();
        for (var entry in data) {
          result[entry.type] =
              BasicEvent(type: entry.type, content: jsonDecode(entry.content));
        }
      });

      return result;
    });
  }

  @override
  Future<List<StoredInboundGroupSession>> getAllInboundGroupSessions() async {
    return runBenchmarked("Get all inbound group sessions", () async {
      var data = await db.select(db.inboundGroupSession).get();

      return (data.map((e) => StoredInboundGroupSession(
          roomId: e.roomId,
          sessionId: e.sessionId,
          pickle: e.pickle,
          content: e.content,
          indexes: e.indexes,
          allowedAtIndex: e.allowedAtIndex,
          uploaded: e.uploaded,
          senderKey: e.senderKey,
          senderClaimedKeys: e.senderClaimedKey))).toList();
    });
  }

  @override
  Future<Map<String, Map>> getAllOlmSessions() async {
    return runBenchmarked("Get all Olm Sessions", () async {
      var data = await db.select(db.olmSessionData).get();

      var result = <String, Map>{};
      for (var entry in data) {
        if (result.containsKey(entry.identityKey) == false) {
          result[entry.identityKey] = {};
        }
        result[entry.identityKey]![entry.sessionId] = {
          "identity_key": entry.identityKey,
          "pickle": entry.pickle,
          "session_id": entry.sessionId,
          "last_received": entry.lastReceived,
        };
      }

      return result;
    });
  }

  @override
  Future<Map<String, dynamic>?> getClient(String name) async {
    return runBenchmarked("Get Client", () async {
      Map<String, dynamic>? result;
      var entry = await (db.select(db.clientData)
            ..where((tbl) => tbl.id.equals(0)))
          .getSingleOrNull();

      if (entry == null) {
        return null;
      }

      result = {};
      result["homeserver_url"] = entry.homeserverUrl;
      result["token"] = entry.token;
      result["token_expires_at"] =
          entry.tokenExpiresAt?.millisecondsSinceEpoch.toString();
      result["refresh_token"] = entry.refreshToken;
      result["user_id"] = entry.userId;
      result["device_id"] = entry.deviceId;
      result["device_name"] = entry.deviceName;
      result["prev_batch"] = entry.prevBatch;
      result["olm_account"] = entry.olmAccount;
      result["sync_filter_id"] = entry.syncFilterId;
      result["oidc_client_id"] = entry.oidcClientId;
      result.removeWhere((key, value) => value == null);

      return result;
    });
  }

  @override
  Future<Event?> getEventById(String eventId, Room room) async {
    return runBenchmarked("Get event by id", () async {
      var data = await (db.select(db.eventData)
            ..where((tbl) =>
                tbl.roomId.equals(room.id) & tbl.eventId.equals(eventId))
            ..limit(1))
          .getSingleOrNull();

      if (data == null) {
        return null;
      }

      return Event.fromJson(jsonDecode(data.content), room);
    });
  }

  @override
  Future<List<String>> getEventIdList(Room room,
      {int start = 0, bool includeSending = false, int? limit}) async {
    return runBenchmarked("Get event id list", () async {
      // ROOSTER: read through transaction fragment cache when inside a tx.
      final sendingFragments =
          includeSending ? await _loadFragments(room.id, true) : null;
      final sentFragments = await _loadFragments(room.id, false);
      if (sentFragments == null) return <String>[];

      final eventIds = sendingFragments != null
          ? <String>[...sendingFragments, ...sentFragments]
          : List<String>.from(sentFragments);
      if (limit != null && eventIds.length > limit) {
        eventIds.removeRange(limit, eventIds.length);
      }

      return eventIds;
    });
  }

  @override
  Future<List<Event>> getEventList(Room room,
      {int start = 0, bool onlySending = false, int? limit}) async {
    return runBenchmarked("Get event list", () async {
      // ROOSTER: read through transaction fragment cache when inside a tx.
      final sendingFragments =
          start == 0 ? await _loadFragments(room.id, true) : null;
      final sentFragments = await _loadFragments(room.id, false);
      if (sentFragments == null) return <Event>[];

      final end =
          min(sentFragments.length, start + (limit ?? sentFragments.length));

      final eventIds = <String>[
        if (sendingFragments != null) ...sendingFragments,
        if (!onlySending && start < sentFragments.length)
          ...sentFragments.getRange(start, end),
      ];

      return _getEventsByIds(eventIds, room);
    });
  }

  Future<List<Event>> _getEventsByIds(List<String> eventIds, Room room) async {
    if (eventIds.isEmpty) return <Event>[];
    // ROOSTER: O(E) map index instead of O(E^2) data.firstWhere, chunked to
    // stay below SQLite's bind parameter limit.
    final byId = <String, EventDataData>{};
    const chunkSize = 500;
    for (var i = 0; i < eventIds.length; i += chunkSize) {
      final chunk = eventIds.sublist(i, min(i + chunkSize, eventIds.length));
      final rows = await (db.select(db.eventData)
            ..where(
                (tbl) => tbl.roomId.equals(room.id) & tbl.eventId.isIn(chunk)))
          .get();
      for (final row in rows) {
        byId[row.eventId] = row;
      }
    }

    final result = <Event>[];
    for (final id in eventIds) {
      final row = byId[id];
      if (row != null) {
        result.add(Event.fromJson(jsonDecode(row.content), room));
      }
    }
    return result;
  }

  @override
  Future<Uint8List?> getFile(Uri mxcUri) async {
    return null;
  }

  @override
  Future<StoredInboundGroupSession?> getInboundGroupSession(
      String roomId, String sessionId) async {
    return runBenchmarked("Get inbound group session", () async {
      var data = await (db.select(db.inboundGroupSession)
            ..where((tbl) =>
                tbl.roomId.equals(roomId) & tbl.sessionId.equals(sessionId)))
          .getSingleOrNull();

      if (data == null) {
        return null;
      }

      return StoredInboundGroupSession(
          roomId: data.roomId,
          sessionId: data.sessionId,
          pickle: data.pickle,
          content: data.content,
          indexes: data.indexes,
          allowedAtIndex: data.allowedAtIndex,
          uploaded: data.uploaded,
          senderKey: data.senderKey,
          senderClaimedKeys: data.senderClaimedKey);
    });
  }

  @override
  Future<List<StoredInboundGroupSession>>
      getInboundGroupSessionsToUpload() async {
    return runBenchmarked("Get inbound group sessions to upload", () async {
      var data = await (db.select(db.inboundGroupSession)
            ..where((tbl) => tbl.uploaded.equals(false)))
          .get();

      return (data.map((e) => StoredInboundGroupSession(
          roomId: e.roomId,
          sessionId: e.sessionId,
          pickle: e.pickle,
          content: e.content,
          indexes: e.indexes,
          allowedAtIndex: e.allowedAtIndex,
          uploaded: e.uploaded,
          senderKey: e.senderKey,
          senderClaimedKeys: e.senderClaimedKey))).toList();
    });
  }

  @override
  Future<List<String>> getLastSentMessageUserDeviceKey(
      String userId, String deviceId) async {
    return runBenchmarked("Get last sent message user device key", () async {
      var data = await (db.select(db.userDeviceKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.deviceId.equals(deviceId)))
          .getSingleOrNull();
      if (data == null) return [];

      return [data.lastSentMessage];
    });
  }

  @override
  Future<List<OlmSession>> getOlmSessions(
      String identityKey, String userId) async {
    return runBenchmarked("Get olm sessions", () async {
      var data = await (db.select(db.olmSessionData)
            ..where((tbl) => tbl.identityKey.equals(identityKey)))
          .get();

      return data
          .map((e) => OlmSession.fromJson({
                'identity_key': e.identityKey,
                'pickle': e.pickle,
                'session_id': e.sessionId,
                'last_received': e.lastReceived
              }, userId))
          .toList();
    });
  }

  @override
  Future<List<OlmSession>> getOlmSessionsForDevices(
      List<String> identityKeys, String userId) async {
    return runBenchmarked("Get olm sessions for devices", () async {
      // ROOSTER: single batched IN query instead of N separate SELECTs.
      if (identityKeys.isEmpty) return <OlmSession>[];
      final result = <OlmSession>[];
      const chunkSize = 500;
      for (var i = 0; i < identityKeys.length; i += chunkSize) {
        final chunk =
            identityKeys.sublist(i, min(i + chunkSize, identityKeys.length));
        final data = await (db.select(db.olmSessionData)
              ..where((tbl) => tbl.identityKey.isIn(chunk)))
            .get();
        for (final e in data) {
          result.add(OlmSession.fromJson({
            'identity_key': e.identityKey,
            'pickle': e.pickle,
            'session_id': e.sessionId,
            'last_received': e.lastReceived,
          }, userId));
        }
      }
      return result;
    });
  }

  @override
  Future<OutboundGroupSession?> getOutboundGroupSession(
      String roomId, String userId) async {
    return runBenchmarked("Get outbound group session", () async {
      var data = await (db.select(db.outboundGroupSessionData)
            ..where((tbl) => tbl.roomId.equals(roomId)))
          .getSingleOrNull();

      if (data == null) return null;

      return OutboundGroupSession.fromJson({
        "room_id": data.roomId,
        "pickle": data.pickle,
        "device_ids": data.deviceIds,
        "creation_time": data.creationTime,
      }, userId);
    });
  }

  @override
  Future<CachedPresence?> getPresence(String userId) async {
    return runBenchmarked("Get presence", () async {
      var data = await (db.select(db.presenceData)
            ..where((tbl) => tbl.userId.equals(userId)))
          .getSingleOrNull();

      if (data == null) return null;

      return CachedPresence.fromJson(jsonDecode(data.presence));
    });
  }

  /// ROOSTER: moves the state an older version stored as unimportant, of a
  /// type that is one of [Client.importantStateEvents] now, to where important
  /// state is read. It was read by neither side otherwise: the rooms load
  /// without it, and [getUnimportantRoomEventStatesForRoom] leaves the
  /// important types out. State already stored as important is newer and stays.
  Future<void> _moveNewlyImportantStates(Client client) async {
    try {
      await db.transaction(() async {
        final types = client.importantStateEvents;
        final states = await (db.select(db.nonPreloadRoomState)
              ..where((tbl) => tbl.type.isIn(types)))
            .get();
        if (states.isEmpty) return;

        await db.batch((batch) {
          batch.insertAll(
            db.preloadRoomState,
            [
              for (final state in states)
                PreloadRoomStateCompanion.insert(
                    roomId: state.roomId,
                    type: state.type,
                    stateKey: state.stateKey,
                    content: state.content),
            ],
            mode: InsertMode.insertOrIgnore,
          );
          batch.deleteWhere(
              db.nonPreloadRoomState, (tbl) => tbl.type.isIn(types));
        });
      });
    } catch (e, s) {
      // The rooms still load, and the next start tries again.
      Logs().e('Could not move the newly important room states', e, s);
    }
  }

  @override
  Future<List<Room>> getRoomList(Client client) async {
    return runBenchmarked("Get room list", () async {
      await _moveNewlyImportantStates(client); // ROOSTER
      final rooms = <String, Room>{};

      await db.transaction(() async {
        var allRooms = await db.select(db.roomData).get();
        var allReceipts = await db.select(db.readReceiptStateData).get();
        // ROOSTER: O(R) map lookup instead of O(R^2) linear scan per room.
        final receiptsByRoomId = <String, ReadReceiptStateDataData>{
          for (final r in allReceipts) r.roomId: r,
        };

        for (var data in allRooms) {
          var room = Room.fromJson(jsonDecode(data.content), client);

          var receipt = receiptsByRoomId[room.id];
          if (receipt != null) {
            room.receiptState =
                LatestReceiptState.fromJson(jsonDecode(receipt.content));
          }

          rooms[room.id] = room;
        }

        var preloadStates = await db.select(db.preloadRoomState).get();

        for (var state in preloadStates) {
          var room = rooms[state.roomId];
          if (room == null) {
            continue;
          }

          var content = jsonDecode(state.content) as Map<String, dynamic>;
          var event = Event.fromJson(content, room);
          room.setState(event);
        }

        var accountDatas = await db.select(db.roomAccountData).get();

        for (var accountData in accountDatas) {
          var event = BasicEvent.fromJson(jsonDecode(accountData.content));

          var room = rooms[accountData.roomId];
          if (room == null) {
            print("Found account data for unknown room ${accountData.roomId}");
            continue;
          }

          room.roomAccountData[event.type] = event;
        }
      });

      return rooms.values.toList();
    });
  }

  @override
  Future<SSSSCache?> getSSSSCache(String type) async {
    return runBenchmarked("Get SSSS Cache", () async {
      var data = await (db.select(db.sSSSCacheData)
            ..where((tbl) => tbl.type.equals(type)))
          .getSingleOrNull();

      if (data == null) {
        return null;
      }

      return SSSSCache(
          type: data.type,
          keyId: data.keyId,
          ciphertext: data.cipherText,
          content: data.content);
    });
  }

  @override
  Future<Room?> getSingleRoom(Client client, String roomId,
      {bool loadImportantStates = true}) {
    return runBenchmarked("Get single room", () async {
      return db.transaction(() async {
        var roomData = await (db.select(db.roomData)
              ..where((tbl) => tbl.roomId.equals(roomId))
              ..limit(1))
            .getSingleOrNull();

        if (roomData == null) {
          return null;
        }

        final room = Room.fromJson(jsonDecode(roomData.content), client);

        var receiptState = await (db.select(db.readReceiptStateData)
              ..where((tbl) => tbl.roomId.equals(roomId))
              ..limit(1))
            .getSingleOrNull();

        var roomAccountData = await (db.select(db.roomAccountData)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .get();

        for (var data in roomAccountData) {
          final event = BasicEvent.fromJson(jsonDecode(data.content));
          room.roomAccountData[event.type] = event;
        }

        if (receiptState != null) {
          room.receiptState =
              LatestReceiptState.fromJson(jsonDecode(receiptState.content));
        }

        if (loadImportantStates) {
          var states = await (db.select(db.preloadRoomState)
                ..where((tbl) => tbl.roomId.equals(roomId)))
              .get();
          for (var state in states) {
            var content = jsonDecode(state.content);
            room.setState(Event.fromJson(content, room));
          }
        }

        return room;
      });
    });
  }

  @override
  Future<List<QueuedToDeviceEvent>> getToDeviceEventQueue() async {
    return runBenchmarked("Get to device event queue", () async {
      var data = await db.transaction(() => db.select(db.toDeviceQueue).get());
      return data
          .map((e) => QueuedToDeviceEvent(
              id: e.id,
              type: e.type,
              txnId: e.txnId,
              content: jsonDecode(e.content)))
          .toList();
    });
  }

  @override
  Future<List<Event>> getUnimportantRoomEventStatesForRoom(
      List<String> events, Room room) async {
    return runBenchmarked("Get unimportant room event states for room",
        () async {
      var states = await (db.select(db.nonPreloadRoomState)
            ..where(
                (tbl) => tbl.roomId.equals(room.id) & tbl.type.isNotIn(events)))
          .get();

      return states
          .map((e) => Event.fromJson(jsonDecode(e.content), room))
          .toList();
    });
  }

  @override
  Future<User?> getUser(String userId, Room room) async {
    return runBenchmarked("Get user", () async {
      var data = await (db.select(db.roomMembers)
            ..where((tbl) =>
                tbl.roomId.equals(room.id) & tbl.userId.equals(userId)))
          .getSingleOrNull();

      if (data == null) {
        return null;
      }

      return Event.fromJson(jsonDecode(data.content), room).asUser;
    });
  }

  @override
  Future<Map<String, DeviceKeysList>> getUserDeviceKeys(Client client) async {
    return db.transaction(() async {
      var keyInfos = await db.select(db.userDeviceKeyInfo).get();

      if (keyInfos.isEmpty) {
        return {};
      }

      final keyIsOutdated = <String, bool>{
        for (var entry in keyInfos) entry.userId: entry.outdated
      };

      final userDeviceKeys = await db.select(db.userDeviceKey).get();

      final userCrossSigningKeys =
          await db.select(db.userCrossSigningKey).get();

      // ROOSTER: pre-group by userId so startup loading is O(U + D + C)
      // instead of O(U * (D + C)).
      final devicesByUser = <String, List<UserDeviceKeyData>>{};
      for (final d in userDeviceKeys) {
        (devicesByUser[d.userId] ??= []).add(d);
      }
      final crossSigningByUser = <String, List<UserCrossSigningKeyData>>{};
      for (final c in userCrossSigningKeys) {
        (crossSigningByUser[c.userId] ??= []).add(c);
      }

      final res = <String, DeviceKeysList>{};

      for (final entry in keyInfos) {
        var crossSigningKeys = crossSigningByUser[entry.userId] ?? const [];

        var childEntries = devicesByUser[entry.userId] ?? const [];

        res[entry.userId] = DeviceKeysList.fromDbJson(
            {
              'client_id': client.id,
              'user_id': entry.userId,
              'outdated': keyIsOutdated[entry.userId],
            },
            childEntries
                .map((e) => {
                      "device_id": e.deviceId,
                      "verified": e.verified,
                      "blocked": e.blocked,
                      "content": jsonDecode(e.content)
                    })
                .toList(),
            crossSigningKeys
                .map((e) => <String, dynamic>{
                      "public_key": e.publicKey,
                      "verified": e.verified,
                      "blocked": e.blocked,
                      "content": jsonDecode(e.content ?? "{}")
                    })
                .toList(),
            client);
      }

      return res;
    });
  }

  @override
  Future<List<User>> getUsers(Room room) async {
    return runBenchmarked("Get users", () async {
      var users = await (db.select(db.roomMembers)
            ..where((tbl) => tbl.roomId.equals(room.id)))
          .get();

      return users
          .map((e) => Event.fromJson(jsonDecode(e.content), room).asUser)
          .toList();
    });
  }

  @override
  Future<bool> importDump(String export) {
    // TODO: implement importDump
    throw UnimplementedError();
  }

  @override
  Future insertClient(
    String name,
    String homeserverUrl,
    String token,
    DateTime? tokenExpiresAt,
    String? refreshToken,
    String userId,
    String? deviceId,
    String? deviceName,
    String? prevBatch,
    String? olmAccount,
    String? oidcClientId,
  ) async {
    return runBenchmarked("Insert client", () async {
      await db.into(db.clientData).insertOnConflictUpdate(
          ClientDataCompanion.insert(
              id: const Value(0),
              name: name,
              homeserverUrl: homeserverUrl,
              token: token,
              tokenExpiresAt: Value(tokenExpiresAt),
              refreshToken: Value(refreshToken),
              userId: userId,
              deviceId: Value(deviceId),
              deviceName: Value(deviceName),
              prevBatch: Value(prevBatch),
              oidcClientId: Value(oidcClientId),
              olmAccount: Value(olmAccount)));
    });
  }

  @override
  Future insertIntoToDeviceQueue(String type, String txnId, String content) {
    return runBenchmarked("Insert into to device queue", () async {
      // ROOSTER: single statement needs no extra SAVEPOINT/transaction wrapper.
      return await db.into(db.toDeviceQueue).insert(
          ToDeviceQueueCompanion.insert(
              type: type, txnId: txnId, content: content));
    });
  }

  @override
  Future markInboundGroupSessionAsUploaded(
      String roomId, String sessionId) async {
    return runBenchmarked("Mark inbound group session as uploaded", () async {
      // ROOSTER: direct SQL UPDATE instead of SELECT + copyWith + REPLACE.
      await (db.update(db.inboundGroupSession)
            ..where((tbl) =>
                tbl.roomId.equals(roomId) & tbl.sessionId.equals(sessionId)))
          .write(const InboundGroupSessionCompanion(uploaded: Value(true)));
    });
  }

  @override
  Future markInboundGroupSessionsAsNeedingUpload() async {
    return runBenchmarked("Mark inbound group sessions as needing upload",
        () async {
      return db.update(db.inboundGroupSession)
        ..write(const InboundGroupSessionCompanion(uploaded: Value(false)));
    });
  }

  @override
  Future<String?> publicKeySeen(String publicKey) async {
    return runBenchmarked("public key seen", () async {
      return (await (db.select(db.seenPublicKey)
                ..where((tbl) => tbl.publicKey.equals(publicKey)))
              .getSingleOrNull())
          ?.deviceId;
    });
  }

  @override
  Future removeEvent(String eventId, String roomId) {
    return runBenchmarked("Remove event", () async {
      // ROOSTER: use transaction fragment cache when inside a transaction and
      // avoid unnecessary inner SAVEPOINTs and no-op writes.
      await (db.delete(db.eventData)
            ..where((tbl) =>
                tbl.roomId.equals(roomId) & tbl.eventId.equals(eventId)))
          .go();

      for (final sending in const [false, true]) {
        final fragments = await _loadFragments(roomId, sending);
        if (fragments == null) continue;
        final key = (roomId, sending);
        final set = _txDepth > 0 ? _txFragmentSets[key] : null;
        if (set != null && !set.contains(eventId)) continue;
        if (fragments.remove(eventId)) {
          set?.remove(eventId);
          await _saveFragments(roomId, sending, fragments);
        }
      }
    });
  }

  @override
  Future removeOutboundGroupSession(String roomId) {
    return runBenchmarked("Remove outbound group session", () async {
      return (db.delete(db.outboundGroupSessionData)
            ..where((tbl) => tbl.roomId.equals(roomId)))
          .go();
    });
  }

  @override
  Future removeUserCrossSigningKey(String userId, String publicKey) {
    return runBenchmarked("remove user cross signing key", () async {
      return (db.delete(db.userCrossSigningKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.publicKey.equals(publicKey)))
          .go();
    });
  }

  @override
  Future removeUserDeviceKey(String userId, String deviceId) {
    return runBenchmarked("Remove user device key", () async {
      return (db.delete(db.userDeviceKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.deviceId.equals(deviceId)))
          .go();
    });
  }

  @override
  Future setBlockedUserCrossSigningKey(
      bool blocked, String userId, String publicKey) async {
    return runBenchmarked("set blocked user cross signing key", () async {
      // ROOSTER: direct SQL UPDATE instead of SELECT + copyWith + REPLACE.
      await (db.update(db.userCrossSigningKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.publicKey.equals(publicKey)))
          .write(UserCrossSigningKeyCompanion(blocked: Value(blocked)));
    });
  }

  @override
  Future setBlockedUserDeviceKey(
      bool blocked, String userId, String deviceId) async {
    return runBenchmarked("set blocked user device key", () async {
      // ROOSTER: direct SQL UPDATE instead of SELECT + copyWith + REPLACE.
      await (db.update(db.userDeviceKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.deviceId.equals(deviceId)))
          .write(UserDeviceKeyCompanion(blocked: Value(blocked)));
    });
  }

  @override
  Future setLastActiveUserDeviceKey(
      int lastActive, String userId, String deviceId) async {
    return runBenchmarked("set last active user device key", () async {
      // ROOSTER: direct SQL UPDATE instead of SELECT + copyWith + REPLACE.
      await (db.update(db.userDeviceKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.deviceId.equals(deviceId)))
          .write(UserDeviceKeyCompanion(lastActive: Value(lastActive)));
    });
  }

  @override
  Future setLastSentMessageUserDeviceKey(
      String lastSentMessage, String userId, String deviceId) async {
    return runBenchmarked("Set last sent message user device key", () async {
      // ROOSTER: direct SQL UPDATE instead of SELECT + copyWith + REPLACE.
      await (db.update(db.userDeviceKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.deviceId.equals(deviceId)))
          .write(
              UserDeviceKeyCompanion(lastSentMessage: Value(lastSentMessage)));
    });
  }

  @override
  Future setRoomPrevBatch(
      String? prevBatch, String roomId, Client client) async {
    return runBenchmarked("set room prev batch", () async {
      await db.transaction(() async {
        var existing = await (db.select(db.roomData)
              ..where((tbl) => tbl.roomId.equals(roomId)))
            .getSingleOrNull();

        if (existing == null) {
          return;
        }

        var room = Room.fromJson(jsonDecode(existing.content), client);
        room.prev_batch = prevBatch;
        var content = jsonEncode(room.toJson());

        await db
            .into(db.roomData)
            .insertOnConflictUpdate(existing.copyWith(content: content));
      });
    });
  }

  @override
  Future setVerifiedUserCrossSigningKey(
      bool verified, String userId, String publicKey) async {
    return runBenchmarked("set verified user cross signing key", () async {
      var existing = await (db.select(db.userCrossSigningKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.publicKey.equals(publicKey)))
          .getSingleOrNull();

      existing ??= UserCrossSigningKeyData(
          userId: userId,
          publicKey: publicKey,
          verified: verified,
          blocked: false);

      await db
          .into(db.userCrossSigningKey)
          .insertOnConflictUpdate(existing.copyWith(verified: verified));
    });
  }

  @override
  Future setVerifiedUserDeviceKey(
      bool verified, String userId, String deviceId) async {
    return runBenchmarked("set verified user device key", () async {
      // ROOSTER: direct SQL UPDATE instead of SELECT + copyWith + REPLACE.
      await (db.update(db.userDeviceKey)
            ..where((tbl) =>
                tbl.userId.equals(userId) & tbl.deviceId.equals(deviceId)))
          .write(UserDeviceKeyCompanion(verified: Value(verified)));
    });
  }

  @override
  Future storeAccountData(String type, Map<String, Object?> content) async {
    return runBenchmarked("Store account data", () async {
      // ROOSTER: single statement needs no extra SAVEPOINT/transaction wrapper.
      await db.into(db.accountData).insertOnConflictUpdate(
          AccountDataCompanion.insert(
              type: type, content: jsonEncode(content)));
    });
  }

  @override
  Future<void> storeEventUpdate(
    String roomId,
    StrippedStateEvent event,
    EventUpdateType type,
    Client client,
  ) async {
    return runBenchmarked("Store event update", () async {
      final tmpRoom =
          client.getRoomById(roomId) ?? Room(id: roomId, client: client);

      if (event.type == EventTypes.Redaction && event is MatrixEvent) {
        final redactionEvent = Event.fromMatrixEvent(event, tmpRoom);

        final eventId = redactionEvent.redacts;

        final redactedEvent =
            eventId != null ? await getEventById(eventId, tmpRoom) : null;

        if (redactedEvent != null) {
          redactedEvent.setRedactionEvent(redactionEvent);

          // ROOSTER: single statement needs no extra SAVEPOINT wrapper.
          var data = EventDataCompanion.insert(
              roomId: roomId,
              eventId: eventId!,
              content: jsonEncode(redactedEvent.toJson()));

          await db.into(db.eventData).insertOnConflictUpdate(data);
        }
      }

      if ([EventUpdateType.timeline, EventUpdateType.history].contains(type) &&
          event is MatrixEvent) {
        final timelineEvent = Event.fromMatrixEvent(event, tmpRoom);
        final eventId = event.eventId;

        final prevEvent = await (db.select(db.eventData)
              ..where((tbl) =>
                  tbl.roomId.equals(roomId) & tbl.eventId.equals(eventId))
              ..limit(1))
            .getSingleOrNull();

        EventStatus? prevStatus;
        if (prevEvent != null) {
          var content = jsonDecode(prevEvent.content) as Map<String, dynamic>;
          final statusInt = content.tryGet<int>('status') ??
              content
                  .tryGetMap<String, dynamic>('unsigned')
                  ?.tryGet<int>(messageSendingStatusKey);

          prevStatus = statusInt == null ? null : eventStatusFromInt(statusInt);
        }

        final newStatus = timelineEvent.status;

        if (!newStatus.isSynced && prevStatus != null && prevStatus.isSynced) {
          return;
        }

        final status = newStatus.isError || prevStatus == null
            ? newStatus
            : latestEventStatus(
                prevStatus,
                newStatus,
              );

        final transactionId = timelineEvent.transactionId;

        // ROOSTER: remove inner SAVEPOINT wrappers and buffer timeline
        // fragment list updates across the enclosing transaction.
        await db.into(db.eventData).insertOnConflictUpdate(
            EventDataCompanion.insert(
                roomId: roomId,
                eventId: eventId,
                content: jsonEncode(timelineEvent)));

        final sending = !status.isSent;
        var fragments = await _loadFragments(roomId, sending);
        final key = (roomId, sending);
        final isNewList = fragments == null;
        fragments ??= <String>[];
        Set<String>? fragSet;
        if (_txDepth > 0) {
          fragSet = _txFragmentSets[key] ??= Set<String>.from(fragments);
        }

        final alreadyPresent = fragSet != null
            ? fragSet.contains(eventId)
            : fragments.contains(eventId);
        var changed = isNewList;

        if (!alreadyPresent) {
          if (type == EventUpdateType.history) {
            fragments.add(eventId);
          } else {
            fragments.insert(0, eventId);
          }
          fragSet?.add(eventId);
          changed = true;
        } else if (status.isSynced &&
            prevStatus != null &&
            prevStatus.isSent &&
            type != EventUpdateType.history) {
          fragments.remove(eventId);
          fragments.insert(0, eventId);
          changed = true;
        }

        if (changed) {
          await _saveFragments(roomId, sending, fragments);
        }

        if (status.isSent) {
          final sendingFrags = await _loadFragments(roomId, true);
          if (sendingFrags != null && sendingFrags.isNotEmpty) {
            final sendingKey = (roomId, true);
            final sendingSet =
                _txDepth > 0 ? _txFragmentSets[sendingKey] : null;
            if (sendingSet == null || sendingSet.contains(eventId)) {
              if (sendingFrags.remove(eventId)) {
                sendingSet?.remove(eventId);
                await _saveFragments(roomId, true, sendingFrags);
              }
            }
          }
        }

        if (!status.isError && !status.isSending && transactionId != null) {
          await removeEvent(transactionId, roomId);
        }
      }

      final stateKey = event.stateKey;
      // Store a common state event
      if (stateKey != null &&
          // Don't store events as state updates when paginating backwards.
          {
            EventUpdateType.timeline,
            EventUpdateType.state,
            EventUpdateType.inviteState,
          }.contains(type)) {
        // ROOSTER: single statement needs no extra SAVEPOINT wrapper.
        if (event.type == EventTypes.RoomMember) {
          await db.into(db.roomMembers).insertOnConflictUpdate(
              RoomMembersCompanion.insert(
                  roomId: roomId,
                  userId: stateKey,
                  content: jsonEncode(event.toJson())));
        } else {
          final eventType = event.type;
          if (client.importantStateEvents.contains(eventType)) {
            var content = event.toJson();
            await db.into(db.preloadRoomState).insertOnConflictUpdate(
                PreloadRoomStateCompanion.insert(
                    roomId: roomId,
                    type: eventType,
                    stateKey: stateKey,
                    content: jsonEncode(content)));
          } else {
            var content = event.toJson();
            await db.into(db.nonPreloadRoomState).insertOnConflictUpdate(
                NonPreloadRoomStateCompanion.insert(
                    roomId: roomId,
                    type: eventType,
                    stateKey: stateKey,
                    content: jsonEncode(content)));
          }
        }
      }
    });
  }

  @override
  Future storeFile(Uri mxcUri, Uint8List bytes, int time) async {
    return null;
  }

  @override
  Future storeInboundGroupSession(
      String roomId,
      String sessionId,
      String pickle,
      String content,
      String indexes,
      String allowedAtIndex,
      String senderKey,
      String senderClaimedKey) {
    return runBenchmarked("Store inbound group session", () async {
      return db.into(db.inboundGroupSession).insertOnConflictUpdate(
          InboundGroupSessionCompanion.insert(
              roomId: roomId,
              sessionId: sessionId,
              pickle: pickle,
              content: content,
              indexes: indexes,
              allowedAtIndex: allowedAtIndex,
              senderKey: senderKey,
              senderClaimedKey: senderClaimedKey,
              uploaded: false));
    });
  }

  @override
  Future storeOlmSession(
      String identityKey, String sessionId, String pickle, int lastReceived) {
    return runBenchmarked("Store olm session", () async {
      return db.into(db.olmSessionData).insertOnConflictUpdate(
          OlmSessionDataCompanion.insert(
              identityKey: identityKey,
              sessionId: sessionId,
              pickle: pickle,
              lastReceived: lastReceived));
    });
  }

  @override
  Future storeOutboundGroupSession(
      String roomId, String pickle, String deviceIds, int creationTime) {
    return runBenchmarked("Store outbound group session", () async {
      return db.into(db.outboundGroupSessionData).insertOnConflictUpdate(
          OutboundGroupSessionDataCompanion.insert(
              roomId: roomId,
              pickle: pickle,
              deviceIds: deviceIds,
              creationTime: creationTime));
    });
  }

  @override
  Future<void> storePresence(String userId, CachedPresence presence) {
    return runBenchmarked("Store presence", () {
      return db.into(db.presenceData).insertOnConflictUpdate(
          PresenceDataCompanion.insert(
              userId: userId, presence: jsonEncode(presence.toJson())));
    });
  }

  @override
  Future storePrevBatch(String prevBatch) async {
    return runBenchmarked("Store prev batch", () async {
      // ROOSTER: direct SQL UPDATE instead of SELECT + copyWith + REPLACE.
      await (db.update(db.clientData)..where((tbl) => tbl.id.equals(0)))
          .write(ClientDataCompanion(prevBatch: Value(prevBatch)));
    });
  }

  @override
  Future<void> storeRoomUpdate(String roomId, SyncRoomUpdate roomUpdate,
      Event? lastEvent, Client client) async {
    return runBenchmarked("Store room update", () async {
      // Leave room if membership is leave
      if (roomUpdate is LeftRoomUpdate) {
        await forgetRoom(roomId);
        return;
      }
      final membership = roomUpdate is LeftRoomUpdate
          ? Membership.leave
          : roomUpdate is InvitedRoomUpdate
              ? Membership.invite
              : Membership.join;

      await db.transaction(() async {
        var existing = await (db.select(db.roomData)
              ..where((tbl) => tbl.roomId.equals(roomId))
              ..limit(1))
            .getSingleOrNull();

        if (existing == null) {
          var content = roomUpdate is JoinedRoomUpdate
              ? Room(
                  client: client,
                  id: roomId,
                  membership: membership,
                  highlightCount:
                      roomUpdate.unreadNotifications?.highlightCount?.toInt() ??
                          0,
                  notificationCount: roomUpdate
                          .unreadNotifications?.notificationCount
                          ?.toInt() ??
                      0,
                  prev_batch: roomUpdate.timeline?.prevBatch,
                  summary: roomUpdate.summary,
                  lastEvent: lastEvent,
                ).toJson()
              : Room(
                  client: client,
                  id: roomId,
                  membership: membership,
                  lastEvent: lastEvent,
                ).toJson();

          var data = RoomDataCompanion.insert(
              roomId: roomId, content: jsonEncode(content));
          await db.into(db.roomData).insertOnConflictUpdate(data);
        } else if (roomUpdate is JoinedRoomUpdate) {
          var current = existing.toCompanion(true);
          final currentRoom =
              Room.fromJson(jsonDecode(current.content.value), client);
          var content = Room(
            client: client,
            id: roomId,
            membership: membership,
            highlightCount:
                roomUpdate.unreadNotifications?.highlightCount?.toInt() ??
                    currentRoom.highlightCount,
            notificationCount:
                roomUpdate.unreadNotifications?.notificationCount?.toInt() ??
                    currentRoom.notificationCount,
            prev_batch:
                roomUpdate.timeline?.prevBatch ?? currentRoom.prev_batch,
            summary: RoomSummary.fromJson(currentRoom.summary.toJson()
              ..addAll(roomUpdate.summary?.toJson() ?? {})),
            lastEvent: lastEvent,
          ).toJson();

          await db.into(db.roomData).insertOnConflictUpdate(
              current.copyWith(content: Value(jsonEncode(content))));
        }
      });
    });
  }

  @override
  Future storeSSSSCache(
      String type, String keyId, String ciphertext, String content) {
    return runBenchmarked("Store ssss cache", () async {
      return db.sSSSCacheData.insertOnConflictUpdate(
          SSSSCacheDataCompanion.insert(
              type: type,
              keyId: keyId,
              cipherText: ciphertext,
              content: content));
    });
  }

  @override
  Future storeSyncFilterId(String syncFilterId) async {
    return runBenchmarked("store sync filter id", () async {
      // ROOSTER: direct SQL UPDATE instead of SELECT + copyWith + REPLACE.
      await (db.update(db.clientData)..where((tbl) => tbl.id.equals(0)))
          .write(ClientDataCompanion(syncFilterId: Value(syncFilterId)));
    });
  }

  @override
  Future storeUserCrossSigningKey(String userId, String publicKey,
      String content, bool verified, bool blocked) {
    return runBenchmarked("Store user cross signing key", () async {
      return db.into(db.userCrossSigningKey).insertOnConflictUpdate(
          UserCrossSigningKeyCompanion.insert(
              userId: userId,
              publicKey: publicKey,
              verified: verified,
              content: Value(content),
              blocked: blocked));
    });
  }

  @override
  Future storeUserDeviceKey(String userId, String deviceId, String content,
      bool verified, bool blocked, int lastActive) {
    return db.into(db.userDeviceKey).insertOnConflictUpdate(
        UserDeviceKeyCompanion.insert(
            userId: userId,
            deviceId: deviceId,
            content: content,
            lastSentMessage: "",
            verified: verified,
            blocked: blocked,
            lastActive: lastActive));
  }

  @override
  Future storeUserDeviceKeysInfo(String userId, bool outdated) {
    return runBenchmarked("Store user device keys info", () async {
      return db.into(db.userDeviceKeyInfo).insertOnConflictUpdate(
          UserDeviceKeyInfoCompanion.insert(
              userId: userId, outdated: outdated));
    });
  }

  @override
  Future<void> transaction(Future<void> Function() action) {
    // ROOSTER: track transaction depth so timeline_fragment_data updates
    // coalesce to a single write per room at outermost commit.
    return db.transaction(() async {
      _txDepth++;
      try {
        await action();
        if (_txDepth == 1) {
          await _flushDirtyFragments();
        }
      } finally {
        _txDepth--;
        if (_txDepth == 0) {
          _txFragments.clear();
          _txFragmentSets.clear();
          _txDirtyFragments.clear();
        }
      }
    });
  }

  @override
  Future updateClient(
    String homeserverUrl,
    String token,
    DateTime? tokenExpiresAt,
    String? refreshToken,
    String userId,
    String? deviceId,
    String? deviceName,
    String? prevBatch,
    String? olmAccount,
    String? oidcClientId,
  ) async {
    return runBenchmarked("Update client", () async {
      var existing = await (db.select(db.clientData)
            ..where((tbl) => tbl.id.equals(0)))
          .getSingleOrNull();

      if (existing == null) {
        return;
      }

      await db.into(db.clientData).insertOnConflictUpdate(
          ClientDataCompanion.insert(
              id: const Value(0),
              name: existing.name,
              homeserverUrl: homeserverUrl,
              token: token,
              tokenExpiresAt: Value(tokenExpiresAt),
              refreshToken: Value(refreshToken),
              userId: userId,
              deviceId: Value(deviceId),
              deviceName: Value(deviceName),
              prevBatch: Value(prevBatch),
              olmAccount: Value(olmAccount),
              oidcClientId: Value(oidcClientId)));
    });
  }

  @override
  Future updateClientKeys(String olmAccount) async {
    return runBenchmarked("Update client keys", () async {
      // ROOSTER: direct SQL UPDATE instead of SELECT + copyWith + REPLACE.
      await (db.update(db.clientData)..where((tbl) => tbl.id.equals(0)))
          .write(ClientDataCompanion(olmAccount: Value(olmAccount)));
    });
  }

  @override
  Future updateInboundGroupSessionAllowedAtIndex(
      String allowedAtIndex, String roomId, String sessionId) async {
    return runBenchmarked("update inbound group session allowed at index",
        () async {
      // ROOSTER: direct SQL UPDATE avoids pulling large pickle/indexes across
      // the isolate and avoids an inner SAVEPOINT.
      await (db.update(db.inboundGroupSession)
            ..where((tbl) =>
                tbl.roomId.equals(roomId) & tbl.sessionId.equals(sessionId)))
          .write(InboundGroupSessionCompanion(
              allowedAtIndex: Value(allowedAtIndex)));
    });
  }

  @override
  Future updateInboundGroupSessionIndexes(
      String indexes, String roomId, String sessionId) async {
    return runBenchmarked("Update inbound group session indexes", () async {
      // ROOSTER: direct SQL UPDATE avoids pulling large pickle across the
      // isolate and avoids an inner SAVEPOINT.
      await (db.update(db.inboundGroupSession)
            ..where((tbl) =>
                tbl.roomId.equals(roomId) & tbl.sessionId.equals(sessionId)))
          .write(InboundGroupSessionCompanion(indexes: Value(indexes)));
    });
  }

  @override
  Future<CachedProfileInformation?> getUserProfile(String userId) {
    return runBenchmarked("Get user profile", () async {
      var data = await (db.select(db.cachedProfileData)
            ..where((tbl) => tbl.userId.equals(userId))
            ..limit(1))
          .getSingleOrNull();

      if (data == null) {
        return null;
      }

      return CachedProfileInformation.fromJson(jsonDecode(data.content));
    });
  }

  @override
  Future<void> markUserProfileAsOutdated(String userId) async {
    return runBenchmarked("Mark user profile as outdated", () async {
      final profile = await getUserProfile(userId);
      if (profile == null) return;

      await storeUserProfile(
          userId,
          CachedProfileInformation.fromProfile(profile,
              outdated: true, updated: profile.updated));
    });
  }

  @override
  Future<void> storeUserProfile(
      String userId, CachedProfileInformation profile) {
    return runBenchmarked("Store user profile", () {
      return db.into(db.cachedProfileData).insertOnConflictUpdate(
          CachedProfileDataCompanion.insert(
              userId: userId, content: jsonEncode(profile.toJson())));
    });
  }

  @override
  Future<bool> deleteFile(Uri mxcUri) async {
    // TODO: implement deleteFile
    return false;
  }

  @override
  Future storeRoomAccountData(String roomId, BasicEvent event) async {
    // ROOSTER: single statement needs no extra SAVEPOINT/transaction wrapper.
    await db.into(db.roomAccountData).insertOnConflictUpdate(
        RoomAccountDataCompanion.insert(
            roomId: roomId,
            type: event.type,
            content: jsonEncode(event.toJson())));
  }

  @override
  Future<void> cacheCustomObject(
      String cacheKey, Map<String, Object?> object) async {
    var time = DateTime.now();

    // ROOSTER: single statement needs no extra SAVEPOINT/transaction wrapper.
    await db.into(db.customCacheData).insertOnConflictUpdate(
        CustomCacheDataCompanion.insert(
            key: cacheKey, content: jsonEncode(object), savedAt: time));
  }

  @override
  Future<({Map<String, Object?> content, DateTime savedAt})?>
      getCustomCacheObject(String cacheKey) async {
    var data = await (db.select(db.customCacheData)
          ..where((tbl) => tbl.key.equals(cacheKey))
          ..limit(1))
        .getSingleOrNull();

    if (data == null) return null;

    return (
      content: jsonDecode(data.content) as Map<String, Object?>,
      savedAt: data.savedAt
    );
  }

  @override
  Future<void> storeLatestReceiptState(
      String roomId, LatestReceiptState receiptState) async {
    // ROOSTER: single statement needs no extra SAVEPOINT/transaction wrapper.
    await db.into(db.readReceiptStateData).insertOnConflictUpdate(
        ReadReceiptStateDataCompanion.insert(
            roomId: roomId, content: jsonEncode(receiptState.toJson())));
  }
}

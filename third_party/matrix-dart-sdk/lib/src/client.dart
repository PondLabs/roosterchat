/*
 *   Famedly Matrix SDK
 *   Copyright (C) 2019, 2020, 2021 Famedly GmbH
 *
 *   This program is free software: you can redistribute it and/or modify
 *   it under the terms of the GNU Affero General Public License as
 *   published by the Free Software Foundation, either version 3 of the
 *   License, or (at your option) any later version.
 *
 *   This program is distributed in the hope that it will be useful,
 *   but WITHOUT ANY WARRANTY; without even the implied warranty of
 *   MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
 *   GNU Affero General Public License for more details.
 *
 *   You should have received a copy of the GNU Affero General Public License
 *   along with this program.  If not, see <https://www.gnu.org/licenses/>.
 */

import 'dart:async';
import 'dart:convert';
import 'dart:core';
import 'dart:math';
import 'dart:typed_data';

import 'package:collection/collection.dart' show IterableExtension;
import 'package:http/http.dart' as http;
import 'package:mime/mime.dart';
import 'package:random_string/random_string.dart';
import 'package:vodozemac/vodozemac.dart' as vod;

import 'package:matrix/encryption.dart';
import 'package:matrix/matrix.dart';
import 'package:matrix/matrix_api_lite/generated/fixed_model.dart';
import 'package:matrix/msc_extensions/msc_unpublished_custom_refresh_token_lifetime/msc_unpublished_custom_refresh_token_lifetime.dart';
import 'package:matrix/src/models/timeline_chunk.dart';
import 'package:matrix/src/sliding_sync/sync_transport_continuity.dart'; // ROOSTER
import 'package:matrix/src/utils/cached_stream_controller.dart';
import 'package:matrix/src/utils/client_init_exception.dart';
import 'package:matrix/src/utils/multilock.dart';
import 'package:matrix/src/utils/request_and_cache.dart';
import 'package:matrix/src/utils/run_benchmarked.dart';
import 'package:matrix/src/utils/run_in_root.dart';
import 'package:matrix/src/utils/sync_update_item_count.dart';
import 'package:matrix/src/utils/try_get_push_rule.dart';
import 'package:matrix/src/utils/versions_comparator.dart';

// ROOSTER: Simplified Sliding Sync (MSC4186), for the app and tests.
export 'package:matrix/src/sliding_sync/sliding_sync_hydration.dart';
export 'package:matrix/src/sliding_sync/sliding_sync_transport.dart';

typedef RoomSorter = int Function(Room a, Room b);

enum LoginState { loggedIn, loggedOut, softLoggedOut }

extension TrailingSlash on Uri {
  Uri stripTrailingSlash() => path.endsWith('/')
      ? replace(path: path.substring(0, path.length - 1))
      : this;
}

const _reservedUploadKey = #matrixReservedUpload; // ROOSTER

/// Runs [upload] so that [Client.uploadContent] within it, through any // ROOSTER
/// async gap, uploads to [mxc], reserved before (`createContent`), with // ROOSTER
/// `PUT /upload/{serverName}/{mediaId}` instead of a new address. The // ROOSTER
/// upload loop of a file message runs in it unchanged. // ROOSTER
R runUploadToReserved<R>(Uri mxc, R Function() upload) => // ROOSTER
    runZoned(upload, zoneValues: {_reservedUploadKey: mxc}); // ROOSTER

/// The reserved mxc an upload in this zone goes to (see // ROOSTER
/// [runUploadToReserved]), or null. // ROOSTER
Uri? currentReservedUpload() => // ROOSTER
    Zone.current[_reservedUploadKey] as Uri?; // ROOSTER

/// Represents a Matrix client to communicate with a
/// [Matrix](https://matrix.org) homeserver and is the entry point for this
/// SDK.
class Client extends MatrixApi {
  int? _id;

  // Keeps track of the currently ongoing syncRequest
  // in case we want to cancel it.
  int _currentSyncId = -1;

  int? get id => _id;

  final FutureOr<DatabaseApi> Function(Client)? legacyDatabaseBuilder;

  DatabaseApi _database;

  DatabaseApi get database => _database;

  set database(DatabaseApi db) {
    if (isLogged()) {
      throw Exception('You can not switch the database while being logged in!');
    }
    _database = db;
  }

  Encryption? get encryption => _encryption;
  Encryption? _encryption;

  Set<KeyVerificationMethod> verificationMethods;

  Set<String> importantStateEvents;

  Set<String> roomPreviewLastEvents;

  Set<String> supportedLoginTypes;

  bool requestHistoryOnLimitedTimeline;

  final bool formatLocalpart;

  final bool mxidLocalPartFallback;

  ShareKeysWith shareKeysWith;

  Future<void> Function(Client client)? onSoftLogout;

  DateTime? get accessTokenExpiresAt => _accessTokenExpiresAt;
  DateTime? _accessTokenExpiresAt;

  // For CommandsClientExtension
  final Map<String, CommandExecutionCallback> commands = {};
  final Filter syncFilter;

  final NativeImplementations nativeImplementations;

  String? _syncFilterId;

  String? get syncFilterId => _syncFilterId;

  final bool convertLinebreaksInFormatting;

  final Duration sendTimelineEventTimeout;

  /// The time the upload loop of `Room.sendFileEvent` reads and waits by. // ROOSTER
  final SendClock sendClock; // ROOSTER

  /// The timeout until a typing indicator gets removed automatically.
  final Duration typingIndicatorTimeout;

  Future<MatrixImageFileResizedResponse?> Function(
    MatrixImageFileResizeArguments,
  )? customImageResizer;

  /// Create a client
  /// [clientName] = unique identifier of this client
  /// [databaseBuilder]: A function that creates the database instance, that will be used.
  /// [legacyDatabaseBuilder]: Use this for your old database implementation to perform an automatic migration
  /// [databaseDestroyer]: A function that can be used to destroy a database instance, for example by deleting files from disk.
  /// [verificationMethods]: A set of all the verification methods this client can handle. Includes:
  ///    KeyVerificationMethod.numbers: Compare numbers. Most basic, should be supported
  ///    KeyVerificationMethod.emoji: Compare emojis
  /// [importantStateEvents]: A set of all the important state events to load when the client connects.
  ///    To speed up performance only a set of state events is loaded on startup, those that are
  ///    needed to display a room list. All the remaining state events are automatically post-loaded
  ///    when opening the timeline of a room or manually by calling `room.postLoad()`.
  ///    This set will always include the following state events:
  ///     - m.room.name
  ///     - m.room.avatar
  ///     - m.room.message
  ///     - m.room.encrypted
  ///     - m.room.encryption
  ///     - m.room.canonical_alias
  ///     - m.room.tombstone
  ///     - *some* m.room.member events, where needed
  /// [roomPreviewLastEvents]: The event types that should be used to calculate the last event
  ///     in a room for the room list.
  /// Set [requestHistoryOnLimitedTimeline] to controll the automatic behaviour if the client
  /// receives a limited timeline flag for a room.
  /// If [mxidLocalPartFallback] is true, then the local part of the mxid will be shown
  /// if there is no other displayname available. If not then this will return "Unknown user".
  /// If [formatLocalpart] is true, then the localpart of an mxid will
  /// be formatted in the way, that all "_" characters are becomming white spaces and
  /// the first character of each word becomes uppercase.
  /// If your client supports more login types like login with token or SSO, then add this to
  /// [supportedLoginTypes]. Set a custom [syncFilter] if you like. By default the app
  /// will use lazy_load_members.
  /// Set [nativeImplementations] to [NativeImplementationsIsolate] in order to
  /// enable the SDK to compute some code in background.
  /// Set [timelineEventTimeout] to the preferred time the Client should retry
  /// sending events on connection problems or to `Duration.zero` to disable it.
  /// Set [customImageResizer] to your own implementation for a more advanced
  /// and faster image resizing experience.
  /// Set [enableDehydratedDevices] to enable experimental support for enabling MSC3814 dehydrated devices.
  Client(
    this.clientName, {
    required DatabaseApi database,
    this.legacyDatabaseBuilder,
    Set<KeyVerificationMethod>? verificationMethods,
    http.Client? httpClient,
    Set<String>? importantStateEvents,

    /// You probably don't want to add state events which are also
    /// in important state events to this list, or get ready to face
    /// only having one event of that particular type in preLoad because
    /// previewEvents are stored with stateKey '' not the actual state key
    /// of your state event
    Set<String>? roomPreviewLastEvents,
    this.pinUnreadRooms = false,
    this.pinInvitedRooms = true,
    @Deprecated('Use [sendTimelineEventTimeout] instead.')
    int? sendMessageTimeoutSeconds,
    this.requestHistoryOnLimitedTimeline = false,
    Set<String>? supportedLoginTypes,
    this.mxidLocalPartFallback = true,
    this.formatLocalpart = true,
    this.nativeImplementations = NativeImplementations.dummy,
    Level? logLevel,
    Filter? syncFilter,
    Duration defaultNetworkRequestTimeout = const Duration(seconds: 35),
    this.sendTimelineEventTimeout = const Duration(minutes: 1),
    this.sendClock = const SendClock(), // ROOSTER
    this.customImageResizer,
    this.shareKeysWith = ShareKeysWith.crossVerifiedIfEnabled,
    this.enableDehydratedDevices = false,
    this.receiptsPublicByDefault = true,

    /// Implement your https://spec.matrix.org/v1.9/client-server-api/#soft-logout
    /// logic here.
    /// Set this to `refreshAccessToken()` for the easiest way to handle the
    /// most common reason for soft logouts.
    /// You can also perform a new login here by passing the existing deviceId.
    this.onSoftLogout,
    @Deprecated(
      'Use `customRefreshTokenLifetime` in `Client.refreshAccessToken() directly.',
    )
    this.customRefreshTokenLifetime,
    this.typingIndicatorTimeout = const Duration(seconds: 30),

    /// When sending a formatted message, converting linebreaks in markdown to
    /// <br/> tags:
    this.convertLinebreaksInFormatting = true,
    this.dehydratedDeviceDisplayName = 'Dehydrated Device',
  })  : _database = database,
        syncFilter = syncFilter ??
            Filter(
              room: RoomFilter(
                state: StateFilter(lazyLoadMembers: true),
              ),
            ),
        importantStateEvents = importantStateEvents ??= {},
        roomPreviewLastEvents = roomPreviewLastEvents ??= {},
        supportedLoginTypes =
            supportedLoginTypes ?? {AuthenticationTypes.password},
        verificationMethods = verificationMethods ?? <KeyVerificationMethod>{},
        super(
          httpClient: FixedTimeoutHttpClient(
            httpClient ?? http.Client(),
            defaultNetworkRequestTimeout,
          ),
        ) {
    if (logLevel != null) Logs().level = logLevel;
    importantStateEvents.addAll([
      EventTypes.RoomName,
      EventTypes.RoomAvatar,
      EventTypes.Encryption,
      EventTypes.RoomCanonicalAlias,
      EventTypes.RoomTombstone,
      EventTypes.SpaceChild,
      EventTypes.SpaceParent,
      EventTypes.RoomCreate,
    ]);
    roomPreviewLastEvents.addAll([
      EventTypes.Message,
      EventTypes.Encrypted,
      EventTypes.Sticker,
      EventTypes.CallInvite,
      EventTypes.CallAnswer,
      EventTypes.CallReject,
      EventTypes.CallHangup,
      EventTypes.GroupCallMember,
    ]);

    // register all the default commands
    registerDefaultCommands();
  }

  @Deprecated(
    'Use `customRefreshTokenLifetime` in `Client.refreshAccessToken() directly.',
  )
  Duration? customRefreshTokenLifetime;

  /// Fetches the refreshToken from the database and tries to get a new
  /// access token from the server and then stores it correctly. Unlike the
  /// pure API call of `Client.refresh()` this handles the complete soft
  /// logout case.
  /// Throws an Exception if there is no refresh token available or the
  /// client is not logged in.
  Future<void> refreshAccessToken({
    /// Experimental feature which allows to send a custom refresh token
    /// lifetime to the server which overrides the default one. Needs server
    /// support.
    Duration? customRefreshTokenLifetime,
  }) async {
    // ignore: deprecated_member_use_from_same_package
    customRefreshTokenLifetime ??= this.customRefreshTokenLifetime;
    final storedClient = await database.getClient(clientName);
    final refreshToken = storedClient?.tryGet<String>('refresh_token');
    final oidcClientId = storedClient?.tryGet<String>('oidc_client_id');
    if (refreshToken == null) {
      throw Exception('No refresh token available');
    }
    final homeserverUrl = homeserver?.toString();
    final userId = userID;
    final deviceId = deviceID;
    if (homeserverUrl == null || userId == null || deviceId == null) {
      throw Exception('Cannot refresh access token when not logged in');
    }

    // ROOSTER: Distinguish legacy /v3/refresh `expires_in_ms` (milliseconds) from OIDC `expires_in` (seconds), and ignore non-positive lifetimes.
    final String newAccessToken;
    final String? newRefreshToken;
    final DateTime? tokenExpiresAt;
    if (oidcClientId == null) {
      // We do not use Matrix Native OIDC so we use the legacy /refresh endpoint:
      final legacyFormat = await refreshWithCustomRefreshTokenLifetime(
        refreshToken,
        refreshTokenLifetimeMs: customRefreshTokenLifetime?.inMilliseconds,
      );
      newAccessToken = legacyFormat.accessToken;
      newRefreshToken = legacyFormat.refreshToken;
      final expiresInMs = legacyFormat.expiresInMs;
      tokenExpiresAt = expiresInMs != null && expiresInMs > 0
          ? DateTime.now().add(Duration(milliseconds: expiresInMs))
          : null;
    } else {
      // We are using Matrix Native OIDC so we fetch the refresh endpoint first:
      final oidcResponse = await oidcRefresh(oidcClientId, refreshToken);
      newAccessToken = oidcResponse.accessToken;
      newRefreshToken = oidcResponse.refreshToken;
      final expiresInSeconds = oidcResponse.expiresIn;
      tokenExpiresAt = expiresInSeconds != null && expiresInSeconds > 0
          ? DateTime.now().add(Duration(seconds: expiresInSeconds))
          : null;
    }

    accessToken = newAccessToken;
    _accessTokenExpiresAt = tokenExpiresAt;
    await database.updateClient(
      homeserverUrl,
      newAccessToken,
      tokenExpiresAt,
      newRefreshToken,
      userId,
      deviceId,
      deviceName,
      prevBatch,
      encryption?.pickledOlmAccount,
      oidcClientId,
    );
  }

  /// The required name for this client.
  final String clientName;

  /// The Matrix ID of the current logged user.
  String? get userID => _userID;
  String? _userID;

  /// This points to the position in the synchronization history.
  String? get prevBatch => _prevBatch;
  String? _prevBatch;

  /// The device ID is an unique identifier for this device.
  String? get deviceID => _deviceID;
  String? _deviceID;

  /// The device name is a human readable identifier for this device.
  String? get deviceName => _deviceName;
  String? _deviceName;

  // for group calls
  // A unique identifier used for resolving duplicate group call
  // sessions from a given device. When the session_id field changes from
  // an incoming m.call.member event, any existing calls from this device in
  // this call should be terminated. The id is generated once per client load.
  String? get groupCallSessionId => _groupCallSessionId;
  String? _groupCallSessionId;

  /// Returns the current login state.
  @Deprecated('Use [onLoginStateChanged.value] instead')
  LoginState get loginState =>
      onLoginStateChanged.value ?? LoginState.loggedOut;

  bool isLogged() => accessToken != null;

  /// A list of all rooms the user is participating or invited.
  List<Room> get rooms => _rooms;
  List<Room> _rooms = [];

  /// Get a list of the archived rooms
  ///
  /// Attention! Archived rooms are only returned if [loadArchive()] was called
  /// beforehand! The state refers to the last retrieval via [loadArchive()]!
  List<ArchivedRoom> get archivedRooms => _archivedRooms;

  bool enableDehydratedDevices = false;

  final String dehydratedDeviceDisplayName;

  /// Whether read receipts are sent as public receipts by default or just as private receipts.
  bool receiptsPublicByDefault = true;

  /// Whether this client supports end-to-end encryption using olm.
  bool get encryptionEnabled => encryption?.enabled == true;

  /// Whether this client is able to encrypt and decrypt files.
  bool get fileEncryptionEnabled => encryptionEnabled;

  String get identityKey => encryption?.identityKey ?? '';

  String get fingerprintKey => encryption?.fingerprintKey ?? '';

  /// Whether this session is unknown to others
  bool get isUnknownSession =>
      userDeviceKeys[userID]?.deviceKeys[deviceID]?.signed != true;

  /// Warning! This endpoint is for testing only!
  set rooms(List<Room> newList) {
    Logs().w('Warning! This endpoint is for testing only!');
    _rooms = newList;
  }

  /// Key/Value store of account data.
  Map<String, BasicEvent> _accountData = {};

  Map<String, BasicEvent> get accountData => _accountData;

  /// Evaluate if an event should notify quickly
  PushruleEvaluator get pushruleEvaluator =>
      _pushruleEvaluator ?? PushruleEvaluator.fromRuleset(PushRuleSet());
  PushruleEvaluator? _pushruleEvaluator;

  void _updatePushrules() {
    final ruleset = TryGetPushRule.tryFromJson(
      _accountData[EventTypes.PushRules]
              ?.content
              .tryGetMap<String, Object?>('global') ??
          {},
    );
    _pushruleEvaluator = PushruleEvaluator.fromRuleset(ruleset);
  }

  /// Presences of users by a given matrix ID
  @Deprecated('Use `fetchCurrentPresence(userId)` instead.')
  Map<String, CachedPresence> presences = {};

  /// ROOSTER: users the database holds no presence for.
  final Set<String> _presenceNotStored = {};

  int _transactionCounter = 0;

  String generateUniqueTransactionId() {
    _transactionCounter++;
    return '$clientName-$_transactionCounter-${DateTime.now().millisecondsSinceEpoch}';
  }

  Room? getRoomByAlias(String alias) {
    for (final room in rooms) {
      if (room.canonicalAlias == alias) return room;
    }
    return null;
  }

  /// Searches in the local cache for the given room and returns null if not
  /// found. If you have loaded the [loadArchive()] before, it can also return
  /// archived rooms.
  // ROOSTER: O(1) room lookup index instead of allocating a combined list and
  // linearly scanning all rooms on every call.
  final Map<String, Room> _roomsById = {};

  void _rebuildRoomsIndex() {
    _roomsById.clear();
    for (final room in _rooms) {
      _roomsById[room.id] = room;
    }
  }

  Room? getRoomById(String id) {
    if (_roomsById.length != _rooms.length) {
      _rebuildRoomsIndex();
    }
    final hit = _roomsById[id];
    if (hit != null) return hit;
    if (_archivedRooms.isNotEmpty) {
      for (final archive in _archivedRooms) {
        if (archive.room.id == id) return archive.room;
      }
    }
    return null;
  }

  // ROOSTER: cache parsed m.direct map and reverse roomId->userId lookup so
  // Room.isDirectChat / directChatMatrixID are O(1) with zero map allocations.
  BasicEvent? _cachedDirectEvent;
  Map<String, Object?>? _cachedDirectContent;
  int _cachedDirectContentLen = -1;
  Map<String, List<String>> _cachedDirectChats = const {};
  Map<String, String> _cachedDirectRoomToUser = const {};

  void _ensureDirectChatsCache() {
    final event = _accountData['m.direct'];
    final content = event?.content;
    final len = content?.length ?? 0;
    if (identical(event, _cachedDirectEvent) &&
        identical(content, _cachedDirectContent) &&
        len == _cachedDirectContentLen) {
      return;
    }
    _cachedDirectEvent = event;
    _cachedDirectContent = content;
    _cachedDirectContentLen = len;
    if (content == null || content.isEmpty) {
      _cachedDirectChats = const {};
      _cachedDirectRoomToUser = const {};
      return;
    }
    final chats = <String, List<String>>{};
    final reverse = <String, String>{};
    for (final entry in content.entries) {
      final list = entry.value;
      final roomIds =
          list is! List ? <String>[] : list.whereType<String>().toList();
      chats[entry.key] = roomIds;
      if (entry.key.isValidMatrixId) {
        for (final roomId in roomIds) {
          reverse.putIfAbsent(roomId, () => entry.key);
        }
      }
    }
    _cachedDirectChats = chats;
    _cachedDirectRoomToUser = reverse;
  }

  /// ROOSTER: O(1) lookup of the m.direct partner user ID for [roomId].
  String? directChatUserIdForRoom(String roomId) {
    _ensureDirectChatsCache();
    return _cachedDirectRoomToUser[roomId];
  }

  // ROOSTER: in-memory cache + in-flight deduplication for requestAndCache()
  // (e.g. getVersions(), getWellknown()), avoiding repeated DB isolate queries
  // and JSON decodes on every sync and media download.
  final Map<String, ({Object? value, DateTime expiresAt})> memoryRequestCache =
      {};
  final Map<String, Future<Object?>> inFlightRequestCache = {};

  void _clearMemoryCaches() {
    memoryRequestCache.clear();
    inFlightRequestCache.clear();
    _presenceNotStored.clear();
    _cachedDirectEvent = null;
    _cachedDirectContent = null;
    _cachedDirectContentLen = -1;
    _cachedDirectChats = const {};
    _cachedDirectRoomToUser = const {};
  }

  Map<String, List<String>> get directChats {
    _ensureDirectChatsCache();
    return {
      for (final entry in _cachedDirectChats.entries)
        entry.key: List<String>.of(entry.value),
    };
  }

  /// Returns the first room ID from the store (the room with the latest event)
  /// which is a private chat with the user [userId].
  /// Returns null if there is none.
  String? getDirectChatFromUserId(String userId) {
    final directChats = _accountData['m.direct']?.content[userId];
    if (directChats is List<dynamic> && directChats.isNotEmpty) {
      final potentialRooms = directChats
          .cast<String>()
          .map(getRoomById)
          .where((room) => room != null && room.membership == Membership.join);
      if (potentialRooms.isNotEmpty) {
        return potentialRooms.fold<Room>(potentialRooms.first!,
            (Room prev, Room? r) {
          if (r == null) {
            return prev;
          }
          final prevLast = prev.lastEvent?.originServerTs ?? DateTime(0);
          final rLast = r.lastEvent?.originServerTs ?? DateTime(0);

          return rLast.isAfter(prevLast) ? r : prev;
        }).id;
      }
    }
    for (final room in rooms) {
      if (room.membership == Membership.invite &&
          room.getState(EventTypes.RoomMember, userID!)?.senderId == userId &&
          room.getState(EventTypes.RoomMember, userID!)?.content['is_direct'] ==
              true) {
        return room.id;
      }
    }
    return null;
  }

  /// Gets discovery information about the domain. The file may include additional keys.
  Future<DiscoveryInformation> getDiscoveryInformationsByUserId(
    String MatrixIdOrDomain,
  ) async {
    try {
      final response = await httpClient.get(
        Uri.https(
          MatrixIdOrDomain.domain ?? '',
          '/.well-known/matrix/client',
        ),
      );
      var respBody = response.body;
      try {
        respBody = utf8.decode(response.bodyBytes);
      } catch (_) {
        // No-OP
      }
      final rawJson = json.decode(respBody);
      return DiscoveryInformation.fromJson(rawJson);
    } catch (_) {
      // we got an error processing or fetching the well-known information, let's
      // provide a reasonable fallback.
      return DiscoveryInformation(
        mHomeserver: HomeserverInformation(
          baseUrl: Uri.https(MatrixIdOrDomain.domain ?? '', ''),
        ),
      );
    }
  }

  /// Checks the supported versions of the Matrix protocol and the supported
  /// login types. Throws an exception if the server is not compatible with the
  /// client and sets [homeserver] to [homeserverUrl] if it is. Supports the
  /// types `Uri` and `String`.
  Future<
      (
        DiscoveryInformation?,
        GetVersionsResponse versions,
        List<LoginFlow>,
        GetAuthMetadataResponse? authMetadata,
      )> checkHomeserver(
    Uri homeserverUrl, {
    bool checkWellKnown = true,

    /// Weither this method should also call `/auth_metadata` to fetch
    /// Matrix native OIDC information. Defaults to if the `/versions` endpoint
    /// returns version v1.15 or higher. Set to `true` to always call the
    /// endpoint if your homeserver supports the endpoint while not fully
    /// supporting version v1.15 yet.
    bool? fetchAuthMetadata,
    Set<String>? overrideSupportedVersions,
  }) async {
    final supportedVersions =
        overrideSupportedVersions ?? Client.supportedVersions;
    try {
      homeserver = homeserverUrl.stripTrailingSlash();

      // Look up well known
      DiscoveryInformation? wellKnown;
      if (checkWellKnown) {
        try {
          wellKnown = await getWellknown();
          final baseUrl = wellKnown.mHomeserver.baseUrl;
          // ROOSTER: the well-known is fetched over HTTPS; a plain-HTTP
          // base_url in it would drop TLS for the whole session. Only a
          // server typed as http:// or one on this machine may use http:.
          if (homeserverUrl.scheme != 'http' &&
              baseUrl.scheme == 'http' &&
              !_isLoopbackHost(baseUrl.host)) {
            throw InsecureDiscoveryException(
              InsecureDiscoveryFailure.baseUrl,
              homeserverUrl,
              baseUrl,
            );
          }
          homeserver = baseUrl.stripTrailingSlash();
        } on WellKnownRedirectException {
          // ROOSTER: a redirect loop or a redirect to a non-HTTP(S) URL is a
          // broken discovery file (FAIL_PROMPT in the spec), not "no file".
          rethrow;
        } on InsecureDiscoveryException {
          rethrow; // ROOSTER
        } catch (e) {
          Logs().v('Found no well known information', e);
        }
      }

      // Check if server supports at least one supported version
      final versions = await getVersions();
      // ROOSTER: Accept exact supported versions or newer backwards-compatible v1.x versions; fail explicitly otherwise instead of assert(false).
      if (!_hasCompatibleServerVersion(versions.versions, supportedVersions)) {
        Logs().w(
          'Server supports the versions: ${versions.versions.toString()} but this application is only compatible with ${supportedVersions.toString()}.',
        );
        throw BadServerVersionsException(
          versions.versions.toSet(),
          supportedVersions,
        );
      }

      // ROOSTER: ask for `auth_metadata` (Matrix v1.15 OAuth 2.0 API) before
      // requiring `/v3/login`: a server whose accounts live in an OAuth
      // authorization server (MAS) may answer `/v3/login` with 404 or no
      // flows, and is still a server we can sign in to.
      fetchAuthMetadata ??= versions.versions.any(
        (v) => isVersionGreaterThanOrEqualTo(v, 'v1.15'),
      );
      GetAuthMetadataResponse? authMetadata;
      if (fetchAuthMetadata) {
        try {
          authMetadata = await getAuthMetadata();
        } on InsecureDiscoveryException {
          // ROOSTER: a redirect to plain HTTP is an attack on the sign-in,
          // not a server without OAuth: do not fall back to /v3/login.
          rethrow;
        } on MatrixException catch (e, s) {
          if (e.error != MatrixError.M_UNRECOGNIZED) {
            Logs().w('Unable to discover OIDC auth metadata.', e, s);
          }
        } catch (e, s) {
          Logs().w('Unable to read OIDC auth metadata.', e, s);
        }
      }

      final List<LoginFlow> loginTypes;
      if (authMetadata == null) {
        loginTypes = await getLoginFlows() ?? [];
        if (!loginTypes.any((f) => supportedLoginTypes.contains(f.type))) {
          throw BadServerLoginTypesException(
            loginTypes.map((f) => f.type).toSet(),
            supportedLoginTypes,
          );
        }
      } else {
        List<LoginFlow> flows;
        try {
          flows = await getLoginFlows() ?? [];
        } catch (e) {
          Logs().v('No legacy login flows next to OAuth 2.0', e);
          flows = [];
        }
        loginTypes = flows;
      }

      return (wellKnown, versions, loginTypes, authMetadata);
    } catch (_) {
      homeserver = null;
      rethrow;
    }
  }

  /// Gets discovery information about the domain. The file may include
  /// additional keys, which MUST follow the Java package naming convention,
  /// e.g. `com.example.myapp.property`. This ensures property names are
  /// suitably namespaced for each application and reduces the risk of
  /// clashes.
  ///
  /// Note that this endpoint is not necessarily handled by the homeserver,
  /// but by another webserver, to be used for discovering the homeserver URL.
  ///
  /// The result of this call is stored in [wellKnown] for later use at runtime.
  @override
  Future<DiscoveryInformation> getWellknown({
    Duration cacheLifetime = const Duration(days: 3),
    bool throwOnUpdateFailure = false,
  }) =>
      requestAndCache(
        () async {
          // ROOSTER: follow 301/302/307/308 (MSC4402, Matrix v1.20).
          final wellKnownResponse = await _getFollowingDiscoveryRedirects(
            Uri.https(
              userID?.domain ?? homeserver!.host,
              '/.well-known/matrix/client',
            ),
          );
          return DiscoveryInformation.fromJson(
            jsonDecode(utf8.decode(wellKnownResponse.bodyBytes))
                as Map<String, Object?>,
          );
        },
        fromJson: DiscoveryInformation.fromJson,
        toJson: (wellKnown) => wellKnown.toJson(),
        cacheKey: 'well_known',
        cacheLifetime: cacheLifetime,
        throwOnUpdateFailure: throwOnUpdateFailure,
      );

  // ROOSTER: MSC4402 (Matrix v1.20) lets `/.well-known/matrix/client` answer
  // with a redirect. Each hop resolves `Location` against the URL it came
  // from; at most [maxWellKnownRedirects] hops, only http(s), no URL twice,
  // and never from https: to http: (InsecureDiscoveryException). The
  // `auth_metadata` fetch follows its redirects through the same rules.
  /// The most redirects followed for `/.well-known/matrix/client`.
  static const int maxWellKnownRedirects = 5;

  static const Set<int> _wellKnownRedirectStatusCodes = {301, 302, 307, 308};

  // On the web `fetch` follows redirects itself (and refuses non-HTTP(S)
  // targets); asking it not to would make it fail on the first one.
  static const bool _browserFollowsRedirects =
      bool.fromEnvironment('dart.library.js_interop');

  Future<http.Response> _getFollowingDiscoveryRedirects(Uri uri) async {
    final seen = <Uri>{uri};
    var current = uri;
    for (var hops = 0;; hops++) {
      final request = http.Request('GET', current)
        ..followRedirects = _browserFollowsRedirects;
      final response =
          await http.Response.fromStream(await httpClient.send(request));
      if (!_wellKnownRedirectStatusCodes.contains(response.statusCode)) {
        return response;
      }
      final location = response.headers['location'];
      if (location == null || location.isEmpty) {
        throw WellKnownRedirectException(
          WellKnownRedirectFailure.missingLocation,
          current,
        );
      }
      final Uri next;
      try {
        next = current.resolve(location.trim());
      } on FormatException {
        throw WellKnownRedirectException(
          WellKnownRedirectFailure.invalidLocation,
          current,
        );
      }
      if (next.scheme != 'https' && next.scheme != 'http') {
        throw WellKnownRedirectException(
          WellKnownRedirectFailure.unsupportedScheme,
          current,
          target: next,
        );
      }
      // ROOSTER: checked before the hop, so nothing is asked of the http: host.
      if (current.scheme == 'https' && next.scheme == 'http') {
        throw InsecureDiscoveryException(
          InsecureDiscoveryFailure.redirect,
          current,
          next,
        );
      }
      if (hops + 1 > maxWellKnownRedirects) {
        throw WellKnownRedirectException(
          WellKnownRedirectFailure.tooManyRedirects,
          current,
          target: next,
        );
      }
      if (!seen.add(next)) {
        throw WellKnownRedirectException(
          WellKnownRedirectFailure.loop,
          current,
          target: next,
        );
      }
      current = next;
    }
  }

  // ROOSTER: a homeserver on this machine (local development).
  static bool _isLoopbackHost(String host) =>
      host == 'localhost' ||
      host == '::1' ||
      RegExp(r'^127\.\d{1,3}\.\d{1,3}\.\d{1,3}$').hasMatch(host);

  /// Checks to see if a username is available, and valid, for the server.
  /// Returns the fully-qualified Matrix user ID (MXID) that has been registered.
  /// You have to call [checkHomeserver] first to set a homeserver.
  @override
  Future<RegisterResponse> register({
    String? username,
    String? password,
    String? deviceId,
    String? initialDeviceDisplayName,
    bool? inhibitLogin,
    bool? refreshToken,
    AuthenticationData? auth,
    AccountKind? kind,
    void Function(InitState)? onInitStateChanged,
  }) async {
    final response = await super.register(
      kind: kind,
      username: username,
      password: password,
      auth: auth,
      deviceId: deviceId,
      initialDeviceDisplayName: initialDeviceDisplayName,
      inhibitLogin: inhibitLogin,
      refreshToken: refreshToken ?? onSoftLogout != null,
    );

    // Connect if there is an access token in the response.
    final accessToken = response.accessToken;
    final deviceId_ = response.deviceId;
    final userId = response.userId;
    final homeserver = this.homeserver;
    if (accessToken == null || deviceId_ == null || homeserver == null) {
      throw Exception(
        'Registered but token, device ID, user ID or homeserver is null.',
      );
    }
    final expiresInMs = response.expiresInMs;
    final tokenExpiresAt = expiresInMs == null
        ? null
        : DateTime.now().add(Duration(milliseconds: expiresInMs));

    await init(
      newToken: accessToken,
      newTokenExpiresAt: tokenExpiresAt,
      newRefreshToken: response.refreshToken,
      newUserID: userId,
      newHomeserver: homeserver,
      newDeviceName: initialDeviceDisplayName ?? '',
      newDeviceID: deviceId_,
      onInitStateChanged: onInitStateChanged,
    );
    return response;
  }

  /// Handles the login and allows the client to call all APIs which require
  /// authentication. Returns false if the login was not successful. Throws
  /// MatrixException if login was not successful.
  /// To just login with the username 'alice' you set [identifier] to:
  /// `AuthenticationUserIdentifier(user: 'alice')`
  /// Maybe you want to set [user] to the same String to stay compatible with
  /// older server versions.
  @override
  Future<LoginResponse> login(
    String type, {
    AuthenticationIdentifier? identifier,
    String? password,
    String? token,
    String? deviceId,
    String? initialDeviceDisplayName,
    bool? refreshToken,
    @Deprecated('Deprecated in favour of identifier.') String? user,
    @Deprecated('Deprecated in favour of identifier.') String? medium,
    @Deprecated('Deprecated in favour of identifier.') String? address,
    void Function(InitState)? onInitStateChanged,
  }) async {
    if (homeserver == null) {
      final domain = identifier is AuthenticationUserIdentifier
          ? identifier.user.domain
          : null;
      if (domain != null) {
        await checkHomeserver(Uri.https(domain, ''));
      } else {
        throw Exception('No homeserver specified!');
      }
    }
    final response = await super.login(
      type,
      identifier: identifier,
      password: password,
      token: token,
      deviceId: deviceId ?? deviceID,
      initialDeviceDisplayName: initialDeviceDisplayName,
      // ignore: deprecated_member_use
      user: user,
      // ignore: deprecated_member_use
      medium: medium,
      // ignore: deprecated_member_use
      address: address,
      refreshToken: refreshToken ?? onSoftLogout != null,
    );

    // Connect if there is an access token in the response.
    final accessToken = response.accessToken;
    final deviceId_ = response.deviceId;
    final userId = response.userId;
    final homeserver_ = homeserver;
    if (homeserver_ == null) {
      throw Exception('Registered but homerserver is null.');
    }

    final expiresInMs = response.expiresInMs;
    final tokenExpiresAt = expiresInMs == null
        ? null
        : DateTime.now().add(Duration(milliseconds: expiresInMs));

    await init(
      newToken: accessToken,
      newTokenExpiresAt: tokenExpiresAt,
      newRefreshToken: response.refreshToken,
      newUserID: userId,
      newHomeserver: homeserver_,
      newDeviceName: initialDeviceDisplayName ?? '',
      newDeviceID: deviceId_,
      onInitStateChanged: onInitStateChanged,
    );
    return response;
  }

  @override
  Future<GetAuthMetadataResponse> getAuthMetadata({
    Duration cacheLifetime = const Duration(days: 3),
    bool throwOnUpdateFailure = false,
  }) =>
      requestAndCache(
        // ROOSTER: the generated call lets the HTTP client follow redirects,
        // which on dart:io goes on to http: too. Follow them by hand, under
        // the well-known's rules, so a downgrade is refused before it is sent.
        () async {
          final response = await _getFollowingDiscoveryRedirects(
            baseUri!.resolveUri(Uri(path: '_matrix/client/v1/auth_metadata')),
          );
          if (response.statusCode != 200) {
            unexpectedResponse(response, response.bodyBytes);
          }
          return GetAuthMetadataResponse.fromJson(
            jsonDecode(utf8.decode(response.bodyBytes)) as Map<String, Object?>,
          );
        },
        fromJson: GetAuthMetadataResponse.fromJson,
        toJson: (response) => response.toJson(),
        cacheKey: 'auth_metadata',
        cacheLifetime: cacheLifetime,
        throwOnUpdateFailure: throwOnUpdateFailure,
      );

  /// Sends a logout command to the homeserver and clears all local data,
  /// including all persistent data from the store.
  @override
  Future<void> logout() async {
    try {
      // Upload keys to make sure all are cached on the next login.
      await encryption?.keyManager.uploadInboundGroupSessions();

      final storedClient = await database.getClient(clientName);
      final oidcClientId = storedClient?.tryGet<String>('oidc_client_id');

      if (oidcClientId == null) {
        // Legacy logout with Matrix spec
        await super.logout();
      } else {
        // Logout with Matrix Native OIDC
        await revokeOidcToken(oidcClientId, accessToken!, 'access_token');
      }
    } catch (e, s) {
      Logs().e('Logout failed', e, s);
      rethrow;
    } finally {
      await clear();
    }
  }

  /// Sends a logout command to the homeserver and clears all local data,
  /// including all persistent data from the store.
  /// Notice: This endpoint does **not** work with Matrix Native OIDC and will
  /// be removed once Matrix < 2.0 becomes deprecated.
  @override
  Future<void> logoutAll() async {
    // Upload keys to make sure all are cached on the next login.
    await encryption?.keyManager.uploadInboundGroupSessions();

    final futures = <Future>[];
    futures.add(super.logoutAll());
    futures.add(clear());
    await Future.wait(futures).catchError((e, s) {
      Logs().e('Logout all failed', e, s);
      throw e;
    });
  }

  /// Run any request and react on user interactive authentication flows here.
  Future<T> uiaRequestBackground<T>(
    Future<T> Function(AuthenticationData? auth) request,
  ) {
    final completer = Completer<T>();
    UiaRequest? uia;
    uia = UiaRequest(
      request: request,
      onUpdate: (state) {
        if (uia != null) {
          if (state == UiaRequestState.done) {
            completer.complete(uia.result);
          } else if (state == UiaRequestState.fail) {
            completer.completeError(uia.error!);
          } else {
            onUiaRequest.add(uia);
          }
        }
      },
    );
    return completer.future;
  }

  /// Returns an existing direct room ID with this user or creates a new one.
  /// By default encryption will be enabled if the client supports encryption
  /// and the other user has uploaded any encryption keys.
  Future<String> startDirectChat(
    String mxid, {
    bool? enableEncryption,
    List<StateEvent>? initialState,
    bool waitForSync = true,
    Map<String, dynamic>? powerLevelContentOverride,
    CreateRoomPreset? preset = CreateRoomPreset.trustedPrivateChat,
    bool skipExistingChat = false,
  }) async {
    // Try to find an existing direct chat
    final directChatRoomId = getDirectChatFromUserId(mxid);
    if (directChatRoomId != null && !skipExistingChat) {
      final room = getRoomById(directChatRoomId);
      if (room != null) {
        if (room.membership == Membership.join) {
          return directChatRoomId;
        } else if (room.membership == Membership.invite) {
          // we might already have an invite into a DM room. If that is the case, we should try to join. If the room is
          // unjoinable, that will automatically leave the room, so in that case we need to continue creating a new
          // room. (This implicitly also prevents the room from being returned as a DM room by getDirectChatFromUserId,
          // because it only returns joined or invited rooms atm.)
          await room.join();
          if (room.membership != Membership.leave) {
            if (waitForSync) {
              if (room.membership != Membership.join) {
                // Wait for room actually appears in sync with the right membership
                await waitForRoomInSync(directChatRoomId, join: true);
              }
            }
            return directChatRoomId;
          }
        }
      }
    }

    enableEncryption ??=
        encryptionEnabled && await userOwnsEncryptionKeys(mxid);
    if (enableEncryption) {
      initialState ??= [];
      if (!initialState.any((s) => s.type == EventTypes.Encryption)) {
        initialState.add(
          StateEvent(
            content: {
              'algorithm': supportedGroupEncryptionAlgorithms.first,
            },
            type: EventTypes.Encryption,
          ),
        );
      }
    }

    // Start a new direct chat
    final roomId = await createRoom(
      invite: [mxid],
      isDirect: true,
      preset: preset,
      initialState: initialState,
      powerLevelContentOverride: powerLevelContentOverride,
    );

    if (waitForSync) {
      final room = getRoomById(roomId);
      if (room == null || room.membership != Membership.join) {
        // Wait for room actually appears in sync
        await waitForRoomInSync(roomId, join: true);
      }
    }

    await Room(id: roomId, client: this).addToDirectChat(mxid);

    return roomId;
  }

  /// Simplified method to create a new group chat. By default it is a private
  /// chat. The encryption is enabled if this client supports encryption and
  /// the preset is not a public chat.
  Future<String> createGroupChat({
    String? groupName,
    bool? enableEncryption,
    List<String>? invite,
    CreateRoomPreset preset = CreateRoomPreset.privateChat,
    List<StateEvent>? initialState,
    Visibility? visibility,
    HistoryVisibility? historyVisibility,
    bool waitForSync = true,
    bool groupCall = false,
    bool federated = true,
    Map<String, dynamic>? powerLevelContentOverride,
  }) async {
    enableEncryption ??=
        encryptionEnabled && preset != CreateRoomPreset.publicChat;
    if (enableEncryption) {
      initialState ??= [];
      if (!initialState.any((s) => s.type == EventTypes.Encryption)) {
        initialState.add(
          StateEvent(
            content: {
              'algorithm': supportedGroupEncryptionAlgorithms.first,
            },
            type: EventTypes.Encryption,
          ),
        );
      }
    }
    if (historyVisibility != null) {
      initialState ??= [];
      if (!initialState.any((s) => s.type == EventTypes.HistoryVisibility)) {
        initialState.add(
          StateEvent(
            content: {
              'history_visibility': historyVisibility.text,
            },
            type: EventTypes.HistoryVisibility,
          ),
        );
      }
    }
    if (groupCall) {
      powerLevelContentOverride ??= {};
      powerLevelContentOverride['events'] ??= {};
      powerLevelContentOverride['events'][EventTypes.GroupCallMember] ??=
          powerLevelContentOverride['events_default'] ?? 0;
    }

    final roomId = await createRoom(
      creationContent: federated ? null : {'m.federate': false},
      invite: invite,
      preset: preset,
      name: groupName,
      initialState: initialState,
      visibility: visibility,
      powerLevelContentOverride: powerLevelContentOverride,
    );

    if (waitForSync) {
      if (getRoomById(roomId) == null) {
        // Wait for room actually appears in sync
        await waitForRoomInSync(roomId, join: true);
      }
    }
    return roomId;
  }

  /// Wait for the room to appear into the enabled section of the room sync.
  /// By default, the function will listen for room in invite, join and leave
  /// sections of the sync.
  Future<SyncUpdate> waitForRoomInSync(
    String roomId, {
    bool join = false,
    bool invite = false,
    bool leave = false,
  }) async {
    if (!join && !invite && !leave) {
      join = true;
      invite = true;
      leave = true;
    }

    // Wait for the next sync where this room appears.
    final syncUpdate = await onSync.stream.firstWhere(
      (sync) =>
          invite && (sync.rooms?.invite?.containsKey(roomId) ?? false) ||
          join && (sync.rooms?.join?.containsKey(roomId) ?? false) ||
          leave && (sync.rooms?.leave?.containsKey(roomId) ?? false),
    );

    // Wait for this sync to be completely processed.
    await onSyncStatus.stream.firstWhere(
      (syncStatus) => syncStatus.status == SyncStatus.finished,
    );
    return syncUpdate;
  }

  /// Checks if the given user has encryption keys. May query keys from the
  /// server to answer this.
  Future<bool> userOwnsEncryptionKeys(String userId) async {
    if (userId == userID) return encryptionEnabled;
    if (_userDeviceKeys[userId]?.deviceKeys.isNotEmpty ?? false) {
      return true;
    }
    final keys = await queryKeys({userId: []});
    return keys.deviceKeys?[userId]?.isNotEmpty ?? false;
  }

  /// Creates a new space and returns the Room ID. The parameters are mostly
  /// the same like in [createRoom()].
  /// Be aware that spaces appear in the [rooms] list. You should check if a
  /// room is a space by using the `room.isSpace` getter and then just use the
  /// room as a space with `room.toSpace()`.
  ///
  /// https://github.com/matrix-org/matrix-doc/blob/matthew/msc1772/proposals/1772-groups-as-rooms.md
  Future<String> createSpace({
    String? name,
    String? topic,
    Visibility visibility = Visibility.public,
    String? spaceAliasName,
    List<String>? invite,
    List<Invite3pid>? invite3pid,
    String? roomVersion,
    bool waitForSync = false,
  }) async {
    final id = await createRoom(
      name: name,
      topic: topic,
      visibility: visibility,
      roomAliasName: spaceAliasName,
      creationContent: {'type': 'm.space'},
      powerLevelContentOverride: {'events_default': 100},
      invite: invite,
      invite3pid: invite3pid,
      roomVersion: roomVersion,
    );

    if (waitForSync) {
      await waitForRoomInSync(id, join: true);
    }

    return id;
  }

  @Deprecated('Use getUserProfile(userID) instead')
  Future<Profile> get ownProfile => fetchOwnProfile();

  /// Returns the user's own displayname and avatar url. In Matrix it is possible that
  /// one user can have different displaynames and avatar urls in different rooms.
  /// Tries to get the profile from homeserver first, if failed, falls back to a profile
  /// from a room where the user exists. Set `useServerCache` to true to get any
  /// prior value from this function
  @Deprecated('Use fetchOwnProfile() instead')
  Future<Profile> fetchOwnProfileFromServer({
    bool useServerCache = false,
  }) async {
    try {
      return await getProfileFromUserId(
        userID!,
        getFromRooms: false,
        cache: useServerCache,
      );
    } catch (e) {
      Logs().w(
        '[Matrix] getting profile from homeserver failed, falling back to first room with required profile',
      );
      return await getProfileFromUserId(
        userID!,
        getFromRooms: true,
        cache: true,
      );
    }
  }

  /// Returns the user's own displayname and avatar url. In Matrix it is possible that
  /// one user can have different displaynames and avatar urls in different rooms.
  /// This returns the profile from the first room by default, override `getFromRooms`
  /// to false to fetch from homeserver.
  Future<Profile> fetchOwnProfile({
    @Deprecated('No longer supported') bool getFromRooms = true,
    @Deprecated('No longer supported') bool cache = true,
  }) =>
      getProfileFromUserId(userID!);

  /// Get the combined profile information for this user. First checks for a
  /// non outdated cached profile before requesting from the server. Cached
  /// profiles are outdated if they have been cached in a time older than the
  /// [maxCacheAge] or they have been marked as outdated by an event in the
  /// sync loop.
  /// In case of an
  ///
  /// [userId] The user whose profile information to get.
  @override
  Future<CachedProfileInformation> getUserProfile(
    String userId, {
    Duration timeout = const Duration(seconds: 30),
    Duration maxCacheAge = const Duration(days: 1),
  }) async {
    final cachedProfile = await database.getUserProfile(userId);
    if (cachedProfile != null &&
        !cachedProfile.outdated &&
        DateTime.now().difference(cachedProfile.updated) < maxCacheAge) {
      return cachedProfile;
    }

    final ProfileInformation profile;
    try {
      profile = await (_userProfileRequests[userId] ??=
          super.getUserProfile(userId).timeout(timeout));
    } catch (e) {
      Logs().d('Unable to fetch profile from server', e);
      if (cachedProfile == null) rethrow;
      return cachedProfile;
    } finally {
      unawaited(_userProfileRequests.remove(userId));
    }

    final newCachedProfile = CachedProfileInformation.fromProfile(
      profile,
      outdated: false,
      updated: DateTime.now(),
    );

    await database.storeUserProfile(userId, newCachedProfile);

    return newCachedProfile;
  }

  final Map<String, Future<ProfileInformation>> _userProfileRequests = {};

  final CachedStreamController<String> onUserProfileUpdate =
      CachedStreamController<String>();

  /// Get the combined profile information for this user from the server or
  /// from the cache depending on the cache value. Returns a `Profile` object
  /// including the given userId but without information about how outdated
  /// the profile is. If you need those, try using `getUserProfile()` instead.
  Future<Profile> getProfileFromUserId(
    String userId, {
    @Deprecated('No longer supported') bool? getFromRooms,
    @Deprecated('No longer supported') bool? cache,
    Duration timeout = const Duration(seconds: 30),
    Duration maxCacheAge = const Duration(days: 1),
  }) async {
    CachedProfileInformation? cachedProfileInformation;
    try {
      cachedProfileInformation = await getUserProfile(
        userId,
        timeout: timeout,
        maxCacheAge: maxCacheAge,
      );
    } catch (e) {
      Logs().d('Unable to fetch profile for $userId', e);
    }

    return Profile(
      userId: userId,
      displayName: cachedProfileInformation?.displayname,
      avatarUrl: cachedProfileInformation?.avatarUrl,
    );
  }

  final List<ArchivedRoom> _archivedRooms = [];

  /// Return an archive room containing the room and the timeline for a specific archived room.
  ArchivedRoom? getArchiveRoomFromCache(String roomId) {
    for (var i = 0; i < _archivedRooms.length; i++) {
      final archive = _archivedRooms[i];
      if (archive.room.id == roomId) return archive;
    }
    return null;
  }

  /// Remove all the archives stored in cache.
  void clearArchivesFromCache() {
    _archivedRooms.clear();
  }

  @Deprecated('Use [loadArchive()] instead.')
  Future<List<Room>> get archive => loadArchive();

  /// Fetch all the archived rooms from the server and return the list of the
  /// room. If you want to have the Timelines bundled with it, use
  /// loadArchiveWithTimeline instead.
  Future<List<Room>> loadArchive() async {
    return (await loadArchiveWithTimeline()).map((e) => e.room).toList();
  }

  // Synapse caches sync responses. Documentation:
  // https://matrix-org.github.io/synapse/latest/usage/configuration/config_documentation.html#caches-and-associated-values
  // At the time of writing, the cache key consists of the following fields:  user, timeout, since, filter_id,
  // full_state, device_id, last_ignore_accdata_streampos.
  // Since we can't pass a since token, the easiest field to vary is the timeout to bust through the synapse cache and
  // give us the actual currently left rooms. Since the timeout doesn't matter for initial sync, this should actually
  // not make any visible difference apart from properly fetching the cached rooms.
  int _archiveCacheBusterTimeout = 0;

  /// Fetch the archived rooms from the server and return them as a list of
  /// [ArchivedRoom] objects containing the [Room] and the associated [Timeline].
  Future<List<ArchivedRoom>> loadArchiveWithTimeline() async {
    _archivedRooms.clear();

    final filter = jsonEncode(
      Filter(
        room: RoomFilter(
          state: StateFilter(lazyLoadMembers: true),
          includeLeave: true,
          timeline: StateFilter(limit: 10),
        ),
      ).toJson(),
    );

    final syncResp = await sync(
      filter: filter,
      timeout: _archiveCacheBusterTimeout,
      setPresence: syncPresence,
    );
    // wrap around and hope there are not more than 30 leaves in 2 minutes :)
    _archiveCacheBusterTimeout = (_archiveCacheBusterTimeout + 1) % 30;

    final leave = syncResp.rooms?.leave;
    if (leave != null) {
      for (final entry in leave.entries) {
        await _storeArchivedRoom(entry.key, entry.value);
      }
    }

    // Sort the archived rooms by last event originServerTs as this is the
    // best indicator we have to sort them. For archived rooms where we don't
    // have any, we move them to the bottom.
    final beginningOfTime = DateTime.fromMillisecondsSinceEpoch(0);
    _archivedRooms.sort(
      (b, a) => (a.room.lastEvent?.originServerTs ?? beginningOfTime)
          .compareTo(b.room.lastEvent?.originServerTs ?? beginningOfTime),
    );

    return _archivedRooms;
  }

  /// [_storeArchivedRoom]
  /// @leftRoom we can pass a room which was left so that we don't loose states
  Future<void> _storeArchivedRoom(
    String id,
    LeftRoomUpdate update, {
    Room? leftRoom,
  }) async {
    final roomUpdate = update;
    final archivedRoom = leftRoom ??
        Room(
          id: id,
          membership: Membership.leave,
          client: this,
          roomAccountData: roomUpdate.accountData
                  ?.asMap()
                  .map((k, v) => MapEntry(v.type, v)) ??
              <String, BasicEvent>{},
        );
    // Set membership of room to leave, in the case we got a left room passed, otherwise
    // the left room would have still membership join, which would be wrong for the setState later
    archivedRoom.membership = Membership.leave;
    final timeline = Timeline(
      room: archivedRoom,
      chunk: TimelineChunk(
        events: roomUpdate.timeline?.events?.reversed
                .toList() // we display the event in the other sence
                .map((e) => Event.fromMatrixEvent(e, archivedRoom))
                .toList() ??
            [],
      ),
    );

    archivedRoom.prev_batch = update.timeline?.prevBatch;

    final stateEvents = roomUpdate.state;
    if (stateEvents != null) {
      await _handleRoomEvents(
        archivedRoom,
        stateEvents,
        EventUpdateType.state,
        store: false,
      );
    }

    // ROOSTER: Matrix v1.16 MSC4222 — apply `state_after` after timeline events
    // on archived/left rooms as well. With it in the update, even empty, the
    // timeline does not define room state.
    final stateAfterEvents = roomUpdate.stateAfter;

    final timelineEvents = roomUpdate.timeline?.events;
    if (timelineEvents != null) {
      await _handleRoomEvents(
        archivedRoom,
        timelineEvents.reversed.toList(),
        EventUpdateType.timeline,
        store: false,
        updateState: stateAfterEvents == null, // ROOSTER
      );
    }

    if (stateAfterEvents != null && stateAfterEvents.isNotEmpty) {
      await _handleRoomEvents(
        archivedRoom,
        stateAfterEvents,
        EventUpdateType.state,
        store: false,
      );
    }

    for (var i = 0; i < timeline.events.length; i++) {
      // Try to decrypt encrypted events but don't update the database.
      if (archivedRoom.encrypted && archivedRoom.client.encryptionEnabled) {
        if (timeline.events[i].type == EventTypes.Encrypted) {
          await archivedRoom.client.encryption!
              .decryptRoomEvent(timeline.events[i])
              .then(
                (decrypted) => timeline.events[i] = decrypted,
              );
        }
      }
    }

    _archivedRooms.add(ArchivedRoom(room: archivedRoom, timeline: timeline));
  }

  @override
  Future<GetVersionsResponse> getVersions({
    Duration cacheLifetime = const Duration(days: 3),
    bool throwOnUpdateFailure = false,
  }) =>
      requestAndCache(
        super.getVersions,
        fromJson: GetVersionsResponse.fromJson,
        toJson: (response) => response.toJson(),
        cacheKey: 'get_versions',
        cacheLifetime: cacheLifetime,
        throwOnUpdateFailure: throwOnUpdateFailure,
      );

  Future<bool> authenticatedMediaSupported() async {
    return (await getVersions()).versions.any(
              (v) => isVersionGreaterThanOrEqualTo(v, 'v1.11'),
            ) ||
        (await getVersions()).unstableFeatures?['org.matrix.msc3916.stable'] ==
            true;
  }

  /// This endpoint allows clients to retrieve the configuration of the content
  /// repository, such as upload limitations.
  /// Clients SHOULD use this as a guide when using content repository endpoints.
  /// All values are intentionally left optional. Clients SHOULD follow
  /// the advice given in the field description when the field is not available.
  ///
  /// **NOTE:** Both clients and server administrators should be aware that proxies
  /// between the client and the server may affect the apparent behaviour of content
  /// repository APIs, for example, proxies may enforce a lower upload size limit
  /// than is advertised by the server on this endpoint.
  @override
  Future<MediaConfig> getConfig({
    Duration cacheLifetime = const Duration(days: 3),
    bool throwOnUpdateFailure = false,
  }) =>
      requestAndCache(
        () async => (await authenticatedMediaSupported())
            ? getConfigAuthed()
            // ignore: deprecated_member_use_from_same_package
            : super.getConfig(),
        fromJson: MediaConfig.fromJson,
        toJson: (response) => response.toJson(),
        cacheKey: 'media_config',
        cacheLifetime: cacheLifetime,
        throwOnUpdateFailure: throwOnUpdateFailure,
      );

  ///
  ///
  /// [serverName] The server name from the `mxc://` URI (the authoritory component)
  ///
  ///
  /// [mediaId] The media ID from the `mxc://` URI (the path component)
  ///
  ///
  /// [allowRemote] Indicates to the server that it should not attempt to fetch the media if
  /// it is deemed remote. This is to prevent routing loops where the server
  /// contacts itself.
  ///
  /// Defaults to `true` if not provided.
  ///
  /// [timeoutMs] The maximum number of milliseconds that the client is willing to wait to
  /// start receiving data, in the case that the content has not yet been
  /// uploaded. The default value is 20000 (20 seconds). The content
  /// repository SHOULD impose a maximum value for this parameter. The
  /// content repository MAY respond before the timeout.
  ///
  ///
  /// [allowRedirect] Indicates to the server that it may return a 307 or 308 redirect
  /// response that points at the relevant media content. When not explicitly
  /// set to `true` the server must return the media content itself.
  ///
  @override
  Future<FileResponse> getContent(
    String serverName,
    String mediaId, {
    bool? allowRemote,
    int? timeoutMs,
    bool? allowRedirect,
  }) async {
    return (await authenticatedMediaSupported())
        ? getContentAuthed(
            serverName,
            mediaId,
            timeoutMs: timeoutMs,
          )
        // ignore: deprecated_member_use_from_same_package
        : super.getContent(
            serverName,
            mediaId,
            allowRemote: allowRemote,
            timeoutMs: timeoutMs,
            allowRedirect: allowRedirect,
          );
  }

  /// This will download content from the content repository (same as
  /// the previous endpoint) but replace the target file name with the one
  /// provided by the caller.
  ///
  /// {{% boxes/warning %}}
  /// {{< changed-in v="1.11" >}} This endpoint MAY return `404 M_NOT_FOUND`
  /// for media which exists, but is after the server froze unauthenticated
  /// media access. See [Client Behaviour](https://spec.matrix.org/unstable/client-server-api/#content-repo-client-behaviour) for more
  /// information.
  /// {{% /boxes/warning %}}
  ///
  /// [serverName] The server name from the `mxc://` URI (the authority component).
  ///
  ///
  /// [mediaId] The media ID from the `mxc://` URI (the path component).
  ///
  ///
  /// [fileName] A filename to give in the `Content-Disposition` header.
  ///
  /// [allowRemote] Indicates to the server that it should not attempt to fetch the media if
  /// it is deemed remote. This is to prevent routing loops where the server
  /// contacts itself.
  ///
  /// Defaults to `true` if not provided.
  ///
  /// [timeoutMs] The maximum number of milliseconds that the client is willing to wait to
  /// start receiving data, in the case that the content has not yet been
  /// uploaded. The default value is 20000 (20 seconds). The content
  /// repository SHOULD impose a maximum value for this parameter. The
  /// content repository MAY respond before the timeout.
  ///
  ///
  /// [allowRedirect] Indicates to the server that it may return a 307 or 308 redirect
  /// response that points at the relevant media content. When not explicitly
  /// set to `true` the server must return the media content itself.
  @override
  Future<FileResponse> getContentOverrideName(
    String serverName,
    String mediaId,
    String fileName, {
    bool? allowRemote,
    int? timeoutMs,
    bool? allowRedirect,
  }) async {
    return (await authenticatedMediaSupported())
        ? getContentOverrideNameAuthed(
            serverName,
            mediaId,
            fileName,
            timeoutMs: timeoutMs,
          )
        // ignore: deprecated_member_use_from_same_package
        : super.getContentOverrideName(
            serverName,
            mediaId,
            fileName,
            allowRemote: allowRemote,
            timeoutMs: timeoutMs,
            allowRedirect: allowRedirect,
          );
  }

  /// Download a thumbnail of content from the content repository.
  /// See the [Thumbnails](https://spec.matrix.org/unstable/client-server-api/#thumbnails) section for more information.
  ///
  /// {{% boxes/note %}}
  /// Clients SHOULD NOT generate or use URLs which supply the access token in
  /// the query string. These URLs may be copied by users verbatim and provided
  /// in a chat message to another user, disclosing the sender's access token.
  /// {{% /boxes/note %}}
  ///
  /// Clients MAY be redirected using the 307/308 responses below to download
  /// the request object. This is typical when the homeserver uses a Content
  /// Delivery Network (CDN).
  ///
  /// [serverName] The server name from the `mxc://` URI (the authority component).
  ///
  ///
  /// [mediaId] The media ID from the `mxc://` URI (the path component).
  ///
  ///
  /// [width] The *desired* width of the thumbnail. The actual thumbnail may be
  /// larger than the size specified.
  ///
  /// [height] The *desired* height of the thumbnail. The actual thumbnail may be
  /// larger than the size specified.
  ///
  /// [method] The desired resizing method. See the [Thumbnails](https://spec.matrix.org/unstable/client-server-api/#thumbnails)
  /// section for more information.
  ///
  /// [timeoutMs] The maximum number of milliseconds that the client is willing to wait to
  /// start receiving data, in the case that the content has not yet been
  /// uploaded. The default value is 20000 (20 seconds). The content
  /// repository SHOULD impose a maximum value for this parameter. The
  /// content repository MAY respond before the timeout.
  ///
  ///
  /// [animated] Indicates preference for an animated thumbnail from the server, if possible. Animated
  /// thumbnails typically use the content types `image/gif`, `image/png` (with APNG format),
  /// `image/apng`, and `image/webp` instead of the common static `image/png` or `image/jpeg`
  /// content types.
  ///
  /// When `true`, the server SHOULD return an animated thumbnail if possible and supported.
  /// When `false`, the server MUST NOT return an animated thumbnail. For example, returning a
  /// static `image/png` or `image/jpeg` thumbnail. When not provided, the server SHOULD NOT
  /// return an animated thumbnail.
  ///
  /// Servers SHOULD prefer to return `image/webp` thumbnails when supporting animation.
  ///
  /// When `true` and the media cannot be animated, such as in the case of a JPEG or PDF, the
  /// server SHOULD behave as though `animated` is `false`.
  @override
  Future<FileResponse> getContentThumbnail(
    String serverName,
    String mediaId,
    int width,
    int height, {
    Method? method,
    bool? allowRemote,
    int? timeoutMs,
    bool? allowRedirect,
    bool? animated,
  }) async {
    return (await authenticatedMediaSupported())
        ? getContentThumbnailAuthed(
            serverName,
            mediaId,
            width,
            height,
            method: method,
            timeoutMs: timeoutMs,
            animated: animated,
          )
        // ignore: deprecated_member_use_from_same_package
        : super.getContentThumbnail(
            serverName,
            mediaId,
            width,
            height,
            method: method,
            timeoutMs: timeoutMs,
            animated: animated,
          );
  }

  /// Get information about a URL for the client. Typically this is called when a
  /// client sees a URL in a message and wants to render a preview for the user.
  ///
  /// {{% boxes/note %}}
  /// Clients should consider avoiding this endpoint for URLs posted in encrypted
  /// rooms. Encrypted rooms often contain more sensitive information the users
  /// do not want to share with the homeserver, and this can mean that the URLs
  /// being shared should also not be shared with the homeserver.
  /// {{% /boxes/note %}}
  ///
  /// [url] The URL to get a preview of.
  ///
  /// [ts] The preferred point in time to return a preview for. The server may
  /// return a newer version if it does not have the requested version
  /// available.
  @override
  Future<PreviewForUrl> getUrlPreview(Uri url, {int? ts}) async {
    return (await authenticatedMediaSupported())
        ? getUrlPreviewAuthed(url, ts: ts)
        // ignore: deprecated_member_use_from_same_package
        : super.getUrlPreview(url, ts: ts);
  }

  /// Uploads a file into the Media Repository of the server and also caches it
  /// in the local database, if it is small enough.
  /// Returns the mxc url. Please note, that this does **not** encrypt
  /// the content. Use `Room.sendFileEvent()` for end to end encryption.
  @override
  Future<Uri> uploadContent(
    Uint8List file, {
    String? filename,
    String? contentType,
  }) async {
    final mediaConfig = await getConfig();
    final maxMediaSize = mediaConfig.mUploadSize;
    if (maxMediaSize != null && maxMediaSize < file.lengthInBytes) {
      throw FileTooBigMatrixException(file.lengthInBytes, maxMediaSize);
    }

    contentType ??= lookupMimeType(filename ?? '', headerBytes: file);
    final reserved = currentReservedUpload(); // ROOSTER
    final mxc = reserved != null // ROOSTER
        ? await _uploadToReserved(
            // ROOSTER
            reserved, // ROOSTER
            file, // ROOSTER
            filename: filename, // ROOSTER
            contentType: contentType, // ROOSTER
          ) // ROOSTER
        : await super.uploadContent(
            // ROOSTER
            file, // ROOSTER
            filename: filename, // ROOSTER
            contentType: contentType, // ROOSTER
          ); // ROOSTER

    final database = this.database;
    if (file.length <= database.maxFileSize) {
      await database.storeFile(
        mxc,
        file,
        DateTime.now().millisecondsSinceEpoch,
      );
    }
    return mxc;
  }

  /// Uploads [file] to [mxc], reserved before: an answer that the media // ROOSTER
  /// is there already (`M_CANNOT_OVERWRITE_MEDIA`) means an earlier // ROOSTER
  /// attempt of the same bytes landed after all. // ROOSTER
  Future<Uri> _uploadToReserved(
    // ROOSTER
    Uri mxc, // ROOSTER
    Uint8List file, {
    // ROOSTER
    String? filename, // ROOSTER
    String? contentType, // ROOSTER
  }) async {
    // ROOSTER
    try {
      // ROOSTER
      await uploadContentToMXC(
        // ROOSTER
        mxc.host, // ROOSTER
        mxc.pathSegments.first, // ROOSTER
        file, // ROOSTER
        filename: filename, // ROOSTER
        contentType: contentType, // ROOSTER
      ); // ROOSTER
    } on MatrixException catch (e) {
      // ROOSTER
      if (e.errcode != 'M_CANNOT_OVERWRITE_MEDIA') rethrow; // ROOSTER
    } // ROOSTER
    return mxc; // ROOSTER
  } // ROOSTER

  /// Uploads [body], [length] bytes, as its request takes them: the file // ROOSTER
  /// is never held whole (file_send_source.dart). Refused by the server's // ROOSTER
  /// limit before [body] is listened to, so nothing of it is read then. // ROOSTER
  Future<Uri> uploadContentStream(
    // ROOSTER
    Stream<List<int>> body, // ROOSTER
    int length, {
    // ROOSTER
    String? filename, // ROOSTER
    String? contentType, // ROOSTER
  }) async {
    // ROOSTER
    // Read from its source, it would go to a new address. // ROOSTER
    if (currentReservedUpload() != null) {
      // ROOSTER
      throw StateError(
          'A reserved mxc takes an upload held in memory'); // ROOSTER
    } // ROOSTER
    final maxMediaSize = (await getConfig()).mUploadSize; // ROOSTER
    if (maxMediaSize != null && maxMediaSize < length) {
      // ROOSTER
      throw FileTooBigMatrixException(length, maxMediaSize); // ROOSTER
    } // ROOSTER
    final requestUri = Uri(
      // ROOSTER
      path: '_matrix/media/v3/upload', // ROOSTER
      queryParameters: {if (filename != null) 'filename': filename}, // ROOSTER
    ); // ROOSTER
    final request = FileSendRequest(
      // ROOSTER
      'POST', // ROOSTER
      baseUri!.resolveUri(requestUri), // ROOSTER
      body, // ROOSTER
      length, // ROOSTER
    ); // ROOSTER
    request.headers['authorization'] = 'Bearer ${bearerToken!}'; // ROOSTER
    if (contentType != null)
      request.headers['content-type'] = contentType; // ROOSTER
    final response = await httpClient.send(request); // ROOSTER
    final responseBody = await response.stream.toBytes(); // ROOSTER
    if (response.statusCode != 200) {
      // ROOSTER
      unexpectedResponse(response, responseBody); // ROOSTER
    } // ROOSTER
    final json = jsonDecode(utf8.decode(responseBody)); // ROOSTER
    final uri = json['content_uri'] as String; // ROOSTER
    if (!uri.startsWith('mxc://'))
      throw Exception('Uri not an mxc URI'); // ROOSTER
    return Uri.parse(uri); // ROOSTER
  } // ROOSTER

  /// Sends a typing notification and initiates a megolm session, if needed
  @override
  Future<void> setTyping(
    String userId,
    String roomId,
    bool typing, {
    int? timeout,
  }) async {
    await super.setTyping(userId, roomId, typing, timeout: timeout);
    final room = getRoomById(roomId);
    if (typing && room != null && encryptionEnabled && room.encrypted) {
      // ignore: unawaited_futures
      encryption?.keyManager.prepareOutboundGroupSession(roomId);
    }
  }

  /// dumps the local database and exports it into a String.
  ///
  /// WARNING: never re-import the dump twice
  ///
  /// This can be useful to migrate a session from one device to a future one.
  Future<String?> exportDump() async {
    await abortSync();
    await dispose(closeDatabase: false);

    final export = await database.exportDump();

    await clear();
    return export;
  }

  /// imports a dumped session
  ///
  /// WARNING: never re-import the dump twice
  Future<bool> importDump(String export) async {
    try {
      // stopping sync loop and subscriptions while keeping DB open
      await dispose(closeDatabase: false);
    } catch (_) {
      // Client was probably not initialized yet.
    }

    final success = await database.importDump(export);

    if (success) {
      try {
        bearerToken = null;

        await init(
          waitForFirstSync: false,
          waitUntilLoadCompletedLoaded: false,
        );
      } catch (e) {
        return false;
      }
    }
    return success;
  }

  /// Uploads a new user avatar for this user. Leave file null to remove the
  /// current avatar.
  Future<void> setAvatar(MatrixFile? file) async {
    if (file == null) {
      // We send an empty String to remove the avatar. Sending Null **should**
      // work but it doesn't with Synapse. See:
      // https://gitlab.com/famedly/company/frontend/famedlysdk/-/issues/254
      await setProfileField(
        userID!,
        'avatar_url',
        {'avatar_url': ''},
      );
      return;
    }
    final uploadResp = await uploadContent(
      file.bytes,
      filename: file.name,
      contentType: file.mimeType,
    );
    await setProfileField(
      userID!,
      'avatar_url',
      {'avatar_url': uploadResp.toString()},
    );
    return;
  }

  /// Returns the global push rules for the logged in user.
  PushRuleSet? get globalPushRules {
    final pushrules = _accountData['m.push_rules']
        ?.content
        .tryGetMap<String, Object?>('global');
    return pushrules != null ? TryGetPushRule.tryFromJson(pushrules) : null;
  }

  /// Returns the device push rules for the logged in user.
  PushRuleSet? get devicePushRules {
    final pushrules = _accountData['m.push_rules']
        ?.content
        .tryGetMap<String, Object?>('device');
    return pushrules != null ? TryGetPushRule.tryFromJson(pushrules) : null;
  }

  static const Set<String> supportedVersions = {
    'v1.1',
    'v1.2',
    'v1.3',
    'v1.4',
    'v1.5',
    'v1.6',
    'v1.7',
    'v1.8',
    'v1.9',
    'v1.10',
    'v1.11',
    'v1.12',
    'v1.13',
    'v1.14',
    // ROOSTER: Matrix spec v1.15-v1.19 support.
    'v1.15',
    'v1.16',
    'v1.17',
    'v1.18',
    'v1.19',
  };

  // ROOSTER: Strict Matrix v1.<minor> spec version matcher and compatibility check.
  static final RegExp _v1SpecVersionPattern = RegExp(r'^v1\.(0|[1-9]\d*)$');

  static int? _parseV1MinorVersion(String version) {
    final match = _v1SpecVersionPattern.firstMatch(version);
    if (match == null) return null;
    return int.tryParse(match.group(1)!);
  }

  static bool _hasCompatibleServerVersion(
    List<String> serverVersions,
    Set<String> supportedVersions,
  ) {
    if (serverVersions.isEmpty || supportedVersions.isEmpty) {
      return false;
    }
    if (serverVersions.any(supportedVersions.contains)) {
      return true;
    }
    int? maxSupportedV1Minor;
    for (final version in supportedVersions) {
      final minor = _parseV1MinorVersion(version);
      if (minor != null &&
          (maxSupportedV1Minor == null || minor > maxSupportedV1Minor)) {
        maxSupportedV1Minor = minor;
      }
    }
    if (maxSupportedV1Minor == null) {
      return false;
    }
    return serverVersions.any((version) {
      final minor = _parseV1MinorVersion(version);
      return minor != null && minor > maxSupportedV1Minor!;
    });
  }

  // ROOSTER: Strict semantic Matrix spec version parser (`v<major>.<minor>`)
  // used to negotiate Matrix v1.16+ features such as `use_state_after`.
  static final RegExp _specVersionPattern =
      RegExp(r'^v(0|[1-9]\d*)\.(0|[1-9]\d*)$');

  static ({int major, int minor})? _parseSpecVersion(String version) {
    final match = _specVersionPattern.firstMatch(version);
    if (match == null) return null;
    final major = int.tryParse(match.group(1)!);
    final minor = int.tryParse(match.group(2)!);
    if (major == null || minor == null) return null;
    return (major: major, minor: minor);
  }

  static bool _supportsSpecVersionAtLeast(
    Iterable<String> serverVersions,
    int minMajor,
    int minMinor,
  ) {
    for (final version in serverVersions) {
      final parsed = _parseSpecVersion(version);
      if (parsed == null) continue;
      if (parsed.major > minMajor ||
          (parsed.major == minMajor && parsed.minor >= minMinor)) {
        return true;
      }
    }
    return false;
  }

  // ROOSTER: `getVersions()` is cached in the database, so asking on every
  // sync costs one request per cache lifetime.
  Future<bool> _supportsUseStateAfter() async {
    try {
      return _supportsSpecVersionAtLeast(
        (await getVersions()).versions,
        1,
        16,
      );
    } catch (e, s) {
      Logs().v(
        'Unable to check server versions for use_state_after; omitting parameter',
        e,
        s,
      );
      return false;
    }
  }

  // ROOSTER: Filter out older state events when paginating backwards (Direction.b)
  // without mutating the source SyncUpdate event list.
  Future<List<MatrixEvent>> _filterStateEventsForDirection(
    Room room,
    List<MatrixEvent> events,
    Direction? direction,
  ) async {
    if (direction != Direction.b) return events;
    await room.postLoad();
    return events.where((stateEvent) {
      final existingState =
          room.getState(stateEvent.type, stateEvent.stateKey ?? '');
      if (existingState == null) return true;
      if (existingState is User) {
        return !(existingState.originServerTs
                ?.isAfter(stateEvent.originServerTs) ??
            true);
      }
      if (existingState is MatrixEvent) {
        return !existingState.originServerTs.isAfter(stateEvent.originServerTs);
      }
      return false;
    }).toList();
  }

  // ROOSTER: Normalize per-thread unread notification counts so omitted
  // `notification_count`/`highlight_count` default to 0 (Matrix v1.4 MSC3773).
  static Map<String, UnreadNotificationCounts> _normalizeThreadNotifications(
    Map<String, UnreadNotificationCounts>? raw,
  ) {
    if (raw == null || raw.isEmpty) return <String, UnreadNotificationCounts>{};
    return {
      for (final entry in raw.entries)
        entry.key: UnreadNotificationCounts(
          notificationCount: entry.value.notificationCount ?? 0,
          highlightCount: entry.value.highlightCount ?? 0,
        ),
    };
  }

  // ROOSTER: The server may omit a thread without notifications, and the whole
  // `unread_thread_notifications` object when no thread has any. So an update
  // that brings either the room counts or the thread counts tells the counts
  // of every thread: the ones it does not name are zero.
  static bool _carriesThreadNotifications(JoinedRoomUpdate update) =>
      update.unreadNotifications != null ||
      update.unreadThreadNotifications != null;

  // ROOSTER: Whether [update] changes the per-thread unread counts of [room].
  static bool _threadNotificationsChange(Room room, JoinedRoomUpdate update) {
    if (!_carriesThreadNotifications(update)) return false;
    final before = room.unreadThreadNotifications;
    final after =
        _normalizeThreadNotifications(update.unreadThreadNotifications);
    if (before.length != after.length) return true;
    for (final entry in after.entries) {
      final counts = before[entry.key];
      if (counts == null ||
          (counts.notificationCount ?? 0) != entry.value.notificationCount ||
          (counts.highlightCount ?? 0) != entry.value.highlightCount) {
        return true;
      }
    }
    return false;
  }

  static const List<String> supportedDirectEncryptionAlgorithms = [
    AlgorithmTypes.olmV1Curve25519AesSha2,
  ];
  static const List<String> supportedGroupEncryptionAlgorithms = [
    AlgorithmTypes.megolmV1AesSha2,
  ];
  static const int defaultThumbnailSize = 800;

  /// The newEvent signal is the most important signal in this concept. Every time
  /// the app receives a new synchronization, this event is called for every signal
  /// to update the GUI. For example, for a new message, it is called:
  /// onRoomEvent( "m.room.message", "!chat_id:server.com", "timeline", {sender: "@bob:server.com", body: "Hello world"} )
  // ignore: deprecated_member_use_from_same_package
  @Deprecated(
    'Use `onTimelineEvent`, `onHistoryEvent` or `onNotification` instead.',
  )
  final CachedStreamController<EventUpdate> onEvent = CachedStreamController();

  /// A stream of all incoming timeline events for all rooms **after**
  /// decryption. The events are coming in the same order as they come down from
  /// the sync.
  final CachedStreamController<Event> onTimelineEvent =
      CachedStreamController();

  /// A stream for all incoming historical timeline events **after** decryption
  /// triggered by a `Room.requestHistory()` call or a method which calls it.
  final CachedStreamController<Event> onHistoryEvent = CachedStreamController();

  /// A stream of incoming Events **after** decryption which **should** trigger
  /// a (local) notification. This includes timeline events but also
  /// invite states. Excluded events are those sent by the user themself or
  /// not matching the push rules.
  final CachedStreamController<Event> onNotification = CachedStreamController();

  /// The onToDeviceEvent is called when there comes a new to device event. It is
  /// already decrypted if necessary.
  final CachedStreamController<ToDeviceEvent> onToDeviceEvent =
      CachedStreamController();

  /// Tells you about to-device and room call specific events in sync
  final CachedStreamController<List<BasicEventWithSender>> onCallEvents =
      CachedStreamController();

  /// Called when the login state e.g. user gets logged out.
  final CachedStreamController<LoginState> onLoginStateChanged =
      CachedStreamController();

  /// Called when the local cache is reset
  final CachedStreamController<bool> onCacheCleared = CachedStreamController();

  /// Encryption errors are coming here.
  final CachedStreamController<SdkError> onEncryptionError =
      CachedStreamController();

  /// When a new sync response is coming in, this gives the complete payload.
  final CachedStreamController<SyncUpdate> onSync = CachedStreamController();

  /// This gives the current status of the synchronization
  final CachedStreamController<SyncStatusUpdate> onSyncStatus =
      CachedStreamController();

  /// Callback will be called on presences.
  @Deprecated(
    'Deprecated, use onPresenceChanged instead which has a timestamp.',
  )
  final CachedStreamController<Presence> onPresence = CachedStreamController();

  /// Callback will be called on presence updates.
  final CachedStreamController<CachedPresence> onPresenceChanged =
      CachedStreamController();

  /// Callback will be called on account data updates.
  @Deprecated('Use `client.onSync` instead')
  final CachedStreamController<BasicEvent> onAccountData =
      CachedStreamController();

  /// Will be called when another device is requesting session keys for a room.
  final CachedStreamController<RoomKeyRequest> onRoomKeyRequest =
      CachedStreamController();

  /// Will be called when another device is requesting verification with this device.
  final CachedStreamController<KeyVerification> onKeyVerificationRequest =
      CachedStreamController();

  /// When the library calls an endpoint that needs UIA the `UiaRequest` is passed down this stream.
  /// The client can open a UIA prompt based on this.
  final CachedStreamController<UiaRequest> onUiaRequest =
      CachedStreamController();

  @Deprecated('This is not in use anywhere anymore')
  final CachedStreamController<Event> onGroupMember = CachedStreamController();

  final CachedStreamController<String> onCancelSendEvent =
      CachedStreamController();

  /// When a state in a room has been updated this will return the room ID
  /// and the state event.
  final CachedStreamController<({String roomId, StrippedStateEvent state})>
      onRoomState = CachedStreamController();

  /// How long should the app wait until it retrys the synchronisation after
  /// an error?
  int syncErrorTimeoutSec = 3;

  bool _initLock = false;

  /// Fetches the corresponding Event object from a notification including a
  /// full Room object with the sender User object in it. Returns null if this
  /// push notification is not corresponding to an existing event.
  /// The client does **not** need to be initialized first. If it is not
  /// initialized, it will only fetch the necessary parts of the database. This
  /// should make it possible to run this parallel to another client with the
  /// same client name.
  /// This also checks if the given event has a readmarker and returns null
  /// in this case.
  Future<Event?> getEventByPushNotification(
    PushNotification notification, {
    bool storeInDatabase = true,
    Duration timeoutForServerRequests = const Duration(seconds: 8),
    bool returnNullIfSeen = true,
  }) async {
    // Get access token if necessary:
    if (!isLogged()) {
      final clientInfoMap = await database.getClient(clientName);
      final token = clientInfoMap?.tryGet<String>('token');
      if (token == null) {
        throw Exception('Client is not logged in.');
      }
      accessToken = token;
    }

    await ensureNotSoftLoggedOut();

    // Check if the notification contains an event at all:
    final eventId = notification.eventId;
    final roomId = notification.roomId;
    if (eventId == null || roomId == null) return null;

    // Create the room object:
    var room =
        getRoomById(roomId) ?? await database.getSingleRoom(this, roomId);
    if (room == null) {
      await oneShotSync()
          .timeout(timeoutForServerRequests)
          .catchError((_) => null);
      room = getRoomById(roomId) ??
          Room(
            id: roomId,
            client: this,
          );
    }

    final roomName = notification.roomName;
    final roomAlias = notification.roomAlias;
    if (roomName != null) {
      room.setState(
        Event(
          eventId: 'TEMP',
          stateKey: '',
          type: EventTypes.RoomName,
          content: {'name': roomName},
          room: room,
          senderId: 'UNKNOWN',
          originServerTs: DateTime.now(),
        ),
      );
    }
    if (roomAlias != null) {
      room.setState(
        Event(
          eventId: 'TEMP',
          stateKey: '',
          type: EventTypes.RoomCanonicalAlias,
          content: {'alias': roomAlias},
          room: room,
          senderId: 'UNKNOWN',
          originServerTs: DateTime.now(),
        ),
      );
    }

    // Load the event from the notification or from the database or from server:
    MatrixEvent? matrixEvent;
    final content = notification.content;
    final sender = notification.sender;
    final type = notification.type;
    if (content != null && sender != null && type != null) {
      matrixEvent = MatrixEvent(
        content: content,
        senderId: sender,
        type: type,
        originServerTs: DateTime.now(),
        eventId: eventId,
        roomId: roomId,
      );
    }
    matrixEvent ??= await database.getEventById(eventId, room);

    try {
      matrixEvent ??= await getOneRoomEvent(roomId, eventId)
          .timeout(timeoutForServerRequests);
    } on MatrixException catch (_) {
      // No access to the MatrixEvent. Search in /notifications
      final notificationsResponse = await getNotifications();
      matrixEvent ??= notificationsResponse.notifications
          .firstWhereOrNull(
            (notification) =>
                notification.roomId == roomId &&
                notification.event.eventId == eventId,
          )
          ?.event;
    }

    if (matrixEvent == null) {
      throw Exception('Unable to find event for this push notification!');
    }

    // If the event was already in database, check if it has a read marker
    // before displaying it.
    if (returnNullIfSeen) {
      if (room.fullyRead == matrixEvent.eventId) {
        return null;
      }
      final readMarkerEvent = await database.getEventById(room.fullyRead, room);

      if (readMarkerEvent != null &&
          readMarkerEvent.originServerTs.isAfter(
            matrixEvent.originServerTs
              // As origin server timestamps are not always correct data in
              // a federated environment, we add 10 minutes to the calculation
              // to reduce the possibility that an event is marked as read which
              // isn't.
              ..add(Duration(minutes: 10)),
          )) {
        return null;
      }
    }

    // Load the sender of this event
    try {
      await room
          .requestUser(matrixEvent.senderId)
          .timeout(timeoutForServerRequests);
    } catch (e, s) {
      Logs().w('Unable to request user for push helper', e, s);
      final senderDisplayName = notification.senderDisplayName;
      if (senderDisplayName != null && sender != null) {
        room.setState(User(sender, displayName: senderDisplayName, room: room));
      }
    }

    // Create Event object and decrypt if necessary
    var event = Event.fromMatrixEvent(
      matrixEvent,
      room,
      status: EventStatus.sent,
    );

    final encryption = this.encryption;
    if (event.type == EventTypes.Encrypted && encryption != null) {
      var decrypted = await encryption.decryptRoomEvent(event);
      if (decrypted.messageType == MessageTypes.BadEncrypted &&
          prevBatch != null) {
        await oneShotSync()
            .timeout(timeoutForServerRequests)
            .catchError((_) => null);

        decrypted = await encryption.decryptRoomEvent(event);
      }
      event = decrypted;
    }

    if (storeInDatabase) {
      await database.transaction(() async {
        await database.storeEventUpdate(
          roomId,
          event,
          EventUpdateType.timeline,
          this,
        );
      });
    }

    return event;
  }

  /// Sets the user credentials and starts the synchronisation.
  ///
  /// Before you can connect you need at least an [accessToken], a [homeserver],
  /// a [userID], a [deviceID], and a [deviceName].
  ///
  /// Usually you don't need to call this method yourself because [login()], [register()]
  /// and even the constructor calls it.
  ///
  /// Sends [LoginState.loggedIn] to [onLoginStateChanged].
  ///
  /// If one of [newToken] is set, but one of [newUserID], [newDeviceID] is
  /// null, then this method calls `/whoami` to fetch user ID and device ID
  /// and rethrows if this request fails.
  ///
  /// Set [waitForFirstSync] and [waitUntilLoadCompletedLoaded] to false to speed this
  /// up. You can then wait for `roomsLoading`, `_accountDataLoading` and
  /// `userDeviceKeysLoading` where it is necessary.
  Future<void> init({
    String? newToken,
    DateTime? newTokenExpiresAt,
    String? newRefreshToken,
    Uri? newHomeserver,
    String? newUserID,
    String? newDeviceName,
    String? newDeviceID,
    String? newOlmAccount,
    String? newOidcClientId,
    bool waitForFirstSync = true,
    bool waitUntilLoadCompletedLoaded = true,

    /// Will be called if the app performs a migration task from the [legacyDatabaseBuilder]
    @Deprecated('Use onInitStateChanged and listen to `InitState.migration`.')
    void Function()? onMigration,

    /// To track what actually happens you can set a callback here.
    void Function(InitState)? onInitStateChanged,
  }) async {
    if (newToken != null && homeserver == null && newHomeserver == null) {
      throw ClientInitPreconditionError(
        'init() can not be performed with an access token when no homeserver was specified.',
      );
    }

    if (_initLock) {
      throw ClientInitPreconditionError(
        '[init()] has been called multiple times!',
      );
    }
    _initLock = true;
    String? olmAccount;
    String? accessToken;
    String? userID;
    var restoring = false; // ROOSTER
    try {
      onInitStateChanged?.call(InitState.initializing);
      Logs().i('Initialize client $clientName');
      if (onLoginStateChanged.value == LoginState.loggedIn) {
        throw ClientInitPreconditionError(
          'User is already logged in! Call [logout()] first!',
        );
      }

      _groupCallSessionId = randomAlpha(12);

      final account = await database.getClient(clientName);
      newRefreshToken ??= account?.tryGet<String>('refresh_token');
      newOidcClientId ??= account?.tryGet<String>('oidc_client_id');
      // can have discovery_information so make sure it also has the proper
      // account creds
      if (account != null &&
          account['homeserver_url'] != null &&
          account['user_id'] != null &&
          account['token'] != null) {
        _id = account['client_id'];
        homeserver = Uri.parse(account['homeserver_url']);
        accessToken = this.accessToken = account['token'];
        final tokenExpiresAtMs =
            int.tryParse(account.tryGet<String>('token_expires_at') ?? '');
        _accessTokenExpiresAt = tokenExpiresAtMs == null
            ? null
            : DateTime.fromMillisecondsSinceEpoch(tokenExpiresAtMs);
        userID = _userID = account['user_id'];
        _deviceID = account['device_id'];
        _deviceName = account['device_name'];
        _syncFilterId = account['sync_filter_id'];
        _prevBatch = account['prev_batch'];
        olmAccount = account['olm_account'];
        restoring = newToken == null; // ROOSTER
      }
      if (newToken != null) {
        accessToken = this.accessToken = newToken;
        _accessTokenExpiresAt = newTokenExpiresAt;
        homeserver = newHomeserver;
        userID = _userID = newUserID;
        _deviceID = newDeviceID;
        _deviceName = newDeviceName;
        olmAccount = newOlmAccount;
      } else {
        accessToken = this.accessToken = newToken ?? accessToken;
        _accessTokenExpiresAt = newTokenExpiresAt ?? accessTokenExpiresAt;
        homeserver = newHomeserver ?? homeserver;
        userID = _userID = newUserID ?? userID;
        _deviceID = newDeviceID ?? _deviceID;
        _deviceName = newDeviceName ?? _deviceName;
        olmAccount = newOlmAccount ?? olmAccount;
      }

      // If we are refreshing the session, we are done here:
      if (onLoginStateChanged.value == LoginState.softLoggedOut) {
        if (newRefreshToken != null && accessToken != null && userID != null) {
          // Store the new tokens:
          await database.updateClient(
            homeserver.toString(),
            accessToken,
            accessTokenExpiresAt,
            newRefreshToken,
            userID,
            _deviceID,
            _deviceName,
            prevBatch,
            encryption?.pickledOlmAccount,
            newOidcClientId,
          );
        }
        onInitStateChanged?.call(InitState.finished);
        onLoginStateChanged.add(LoginState.loggedIn);
        return;
      }

      if (accessToken != null && (userID == null || deviceID == null)) {
        final userInfo = await getTokenOwner();
        _userID = userID = userInfo.userId;
        _deviceID = userInfo.deviceId;
      }

      if (accessToken == null || homeserver == null || userID == null) {
        if (legacyDatabaseBuilder != null) {
          await _migrateFromLegacyDatabase(
            onInitStateChanged: onInitStateChanged,
            onMigration: onMigration,
          );
          if (isLogged()) {
            onInitStateChanged?.call(InitState.finished);
            return;
          }
        }
        // we aren't logged in
        await encryption?.dispose();
        _encryption = null;
        onLoginStateChanged.add(LoginState.loggedOut);
        Logs().i('User is not logged in.');
        _initLock = false;
        onInitStateChanged?.call(InitState.finished);
        return;
      }

      await encryption?.dispose();
      if (vod.isInitialized()) {
        try {
          _encryption = Encryption(client: this);
        } catch (e) {
          Logs().e('Error initializing encryption $e');
          await encryption?.dispose();
          _encryption = null;
        }
      }
      onInitStateChanged?.call(InitState.settingUpEncryption);
      await encryption?.init(olmAccount);

      if (id != null) {
        await database.updateClient(
          homeserver.toString(),
          accessToken,
          accessTokenExpiresAt,
          newRefreshToken,
          userID,
          _deviceID,
          _deviceName,
          prevBatch,
          encryption?.pickledOlmAccount,
          newOidcClientId,
        );
      } else {
        _id = await database.insertClient(
          clientName,
          homeserver.toString(),
          accessToken,
          accessTokenExpiresAt,
          newRefreshToken,
          userID,
          _deviceID,
          _deviceName,
          prevBatch,
          encryption?.pickledOlmAccount,
          newOidcClientId,
        );
      }
      userDeviceKeysLoading = database
          .getUserDeviceKeys(this)
          .then((keys) => _userDeviceKeys = keys);
      roomsLoading = database.getRoomList(this).then((rooms) async {
        _rooms = rooms;
        _rebuildRoomsIndex(); // ROOSTER
        // ROOSTER: with the per-thread unread counts they had.
        await _restoreUnreadThreadNotifications();
        await _restoreStickyEvents(); // ROOSTER: T5.2
        _sortRooms();
      });
      _accountDataLoading = database.getAccountData().then((data) {
        _accountData = data;
        _updatePushrules();
      });
      // ignore: deprecated_member_use_from_same_package
      presences.clear();
      if (waitUntilLoadCompletedLoaded) {
        onInitStateChanged?.call(InitState.loadingData);
        await userDeviceKeysLoading;
        await roomsLoading;
        await _accountDataLoading;
        await _discoveryDataLoading;
      }

      _initLock = false;
      onLoginStateChanged.add(LoginState.loggedIn);
      Logs().i(
        'Successfully connected as ${userID.localpart} with ${homeserver.toString()}',
      );

      /// Timeout of 0, so that we don't see a spinner for 30 seconds.
      firstSyncReceived = _sync(timeout: Duration.zero);
      if (waitForFirstSync) {
        onInitStateChanged?.call(InitState.waitingForFirstSync);
        await firstSyncReceived;
      }
      onInitStateChanged?.call(InitState.finished);
      return;
    } on ClientInitPreconditionError {
      onInitStateChanged?.call(InitState.error);
      rethrow;
    } catch (e, s) {
      Logs().wtf('Client initialization failed', e, s);
      onLoginStateChanged.addError(e, s);
      onInitStateChanged?.call(InitState.error);
      final clientInitException = ClientInitException(
        e,
        homeserver: homeserver,
        accessToken: accessToken,
        userId: userID,
        deviceId: deviceID,
        deviceName: deviceName,
        olmAccount: olmAccount,
      );
      // ROOSTER: an account already signed in on this device is left as it
      // is on disk. A database locked for a moment, a full disk or one stored
      // row that would not parse used to sign the person out here and delete
      // everything, message keys included; the next start can still open it.
      if (restoring) {
        await abortSync();
        _backgroundSync = true;
        await _forgetSession();
      } else {
        await clear();
      }
      throw clientInitException;
    } finally {
      _initLock = false;
    }
  }

  /// Used for testing only
  void setUserId(String s) {
    _userID = s;
  }

  /// Resets all settings and stops the synchronisation.
  Future<void> clear() async {
    Logs().outputEvents.clear();
    DatabaseApi? legacyDatabase;
    if (legacyDatabaseBuilder != null) {
      // If there was data in the legacy db, it will never let the SDK
      // completely log out as we migrate data from it, everytime we `init`
      legacyDatabase = await legacyDatabaseBuilder?.call(this);
    }
    try {
      await abortSync();
      await database.clear();
      await legacyDatabase?.clear();
      _backgroundSync = true;
    } catch (e, s) {
      Logs().e('Unable to clear database', e, s);
      await database.delete();
      await legacyDatabase?.delete();
      legacyDatabase = null;
      await dispose();
    }

    await _forgetSession(); // ROOSTER
  }

  /// ROOSTER: Signed out as far as this run goes; nothing stored is touched.
  Future<void> _forgetSession() async {
    _id = accessToken = _syncFilterId = homeserver =
        _userID = _deviceID = _deviceName = _prevBatch = _trackedUserIds = null;
    _rooms = [];
    _roomsById.clear(); // ROOSTER
    _clearMemoryCaches(); // ROOSTER
    _eventsPendingDecryption.clear();
    _unansweredKeyQueries.clear(); // ROOSTER
    // ROOSTER: Sliding Sync starts again with the next login.
    _syncContinuity = _slidingSync = _slidingSyncFallbackReason = null;
    _syncContinuityLoaded = false;
    await encryption?.dispose();
    _encryption = null;
    onLoginStateChanged.add(LoginState.loggedOut);
  }

  // ROOSTER: Simplified Sliding Sync (MSC4186, Matrix 2.0). The loop uses
  // it when the homeserver announces it in `/_matrix/client/versions` and
  // [forceLegacySync] is off; `/v3/sync` otherwise, as before. A refusal
  // (404, 405, M_UNRECOGNIZED) sends the loop back to `/v3/sync` for the
  // rest of the run. See third_party/README.md, "Simplified Sliding Sync".

  /// ROOSTER: Keeps the sync loop on `/v3/sync` even where the homeserver
  /// offers Simplified Sliding Sync. Set while Sliding Sync runs, the next
  /// request goes to `/v3/sync`, losing and repeating no to-device message.
  bool forceLegacySync = false;

  /// ROOSTER: Why this run went back to `/v3/sync` from Sliding Sync, or
  /// null.
  String? get slidingSyncFallbackReason => _slidingSyncFallbackReason;
  String? _slidingSyncFallbackReason;

  /// ROOSTER: The transport the sync loop uses now.
  SyncTransport get syncTransport =>
      onSyncTransportChanged.value ?? SyncTransport.v3;

  /// ROOSTER: Each change of [syncTransport].
  final CachedStreamController<SyncTransport> onSyncTransportChanged =
      CachedStreamController();

  /// ROOSTER: The Sliding Sync connection while the loop uses it (room
  /// subscriptions go on it).
  SlidingSyncTransport? get slidingSync => _slidingSync;
  SlidingSyncTransport? _slidingSync;

  /// ROOSTER: Null for an account that never could use Sliding Sync: the
  /// `/v3/sync` loop is then the one it always was.
  SyncTransportContinuity? _syncContinuity;
  bool _syncContinuityLoaded = false;
  bool _slidingSyncAnnounced = false;

  /// ROOSTER: The rooms a Sliding Sync answer brings for the first time on
  /// its connection (`initial`), while it is processed: their events are
  /// the room as it is, not news, so they notify no one (like an initial
  /// `/v3/sync`).
  Set<String> _quietSlidingSyncRooms = const {};

  /// ROOSTER: Set while a Sliding Sync answer is processed: MSC4186 has no
  /// per-thread unread counts, so an answer says nothing about them (there
  /// are none to keep: see [_dropThreadNotificationsForSlidingSync]).
  bool _syncWithoutThreadCounts = false;

  /// ROOSTER: T6.6. Under Sliding Sync the room's own counts from the
  /// server are the authority. The per-thread counts `/v3/sync` left
  /// (held, or restored at a restart) would add to the badge until each
  /// thread is read here, a read on another device never clearing them;
  /// so they are dropped, and stored dropped, in every room (some are not
  /// in its answers yet): with its first answer when Sliding Sync takes
  /// over (a server that announces it and refuses it keeps `/v3/sync` and
  /// its counts), before each request once it is the transport (counts
  /// stored before T6.6). Nothing brings them back while it is the
  /// transport, so nothing stores them again; back on `/v3/sync` they come
  /// from the server again.
  Future<void> _dropThreadNotificationsForSlidingSync() async {
    await roomsLoading;
    var dropped = false;
    for (final room in rooms) {
      if (room.unreadThreadNotifications.isEmpty) continue;
      room.unreadThreadNotifications = {};
      dropped = true;
    }
    if (dropped || _threadNotificationsDirty) {
      await storeUnreadThreadNotifications();
    }
  }

  /// ROOSTER: Whether events of [room] in this sync are news to announce
  /// (notifications, call events).
  bool _announcesNewEvents(Room room) =>
      prevBatch != null && !_quietSlidingSyncRooms.contains(room.id);

  /// ROOSTER: A limited timeline that overlaps what the database holds has
  /// no gap: a new Sliding Sync connection sends the latest events of a
  /// room the client knows with `limited`, which is not a reason to drop
  /// the stored timeline.
  Future<void> _keepTimelinesWithoutGap(SyncUpdate update) async {
    for (final entry in update.rooms?.join?.entries ??
        const <MapEntry<String, JoinedRoomUpdate>>[]) {
      final timeline = entry.value.timeline;
      final room = getRoomById(entry.key);
      if (timeline?.limited != true || room == null) continue;
      // The newest events of the stored timeline, where an overlap is.
      final stored = (await database.getEventIdList(room, limit: 100)).toSet();
      if (timeline!.events?.any((e) => stored.contains(e.eventId)) ?? false) {
        timeline.limited = false;
      }
    }
  }

  void _setSyncTransport(SyncTransport transport) {
    if (onSyncTransportChanged.value != transport) {
      onSyncTransportChanged.add(transport);
    }
  }

  /// ROOSTER: Whether this sync goes through Sliding Sync.
  Future<bool> _chooseSlidingSync() async {
    var paths = const <String>[];
    try {
      paths = SlidingSyncEndpoint.pathsFor(await getVersions());
    } catch (e, s) {
      Logs().v('Unable to check the server versions for Sliding Sync', e, s);
    }
    _slidingSyncAnnounced = paths.isNotEmpty;
    if (!_syncContinuityLoaded) {
      _syncContinuityLoaded = true;
      try {
        final stored = await database
            .getCustomCacheObject(SyncTransportContinuity.cacheKey);
        if (stored != null) {
          _syncContinuity = SyncTransportContinuity.fromJson(stored.content);
        }
      } catch (e, s) {
        Logs().w('Unable to read the sync transport state', e, s);
      }
    }
    if (paths.isEmpty ||
        forceLegacySync ||
        _slidingSyncFallbackReason != null) {
      return false;
    }
    final continuity = _syncContinuity;
    _slidingSync ??= SlidingSyncTransport(this, paths: [...paths])
      ..pos = continuity?.transport == SyncTransport.slidingSync
          ? continuity?.pos
          : null
      ..toDeviceSince = continuity?.toDeviceSince;
    return true;
  }

  /// ROOSTER: The users' device lists are marked outdated, so their keys
  /// are downloaded again: what a sync that cannot say what changed since
  /// the last one (a new Sliding Sync connection, an initial `/v3/sync`)
  /// leaves to do.
  Future<void> _markDeviceListsOutdated(Iterable<String> userIds) async {
    for (final userId in userIds.toList()) {
      final keys = _userDeviceKeys[userId];
      if (keys == null || keys.outdated) continue;
      keys.outdated = true;
      await database.storeUserDeviceKeysInfo(userId, true);
    }
  }

  /// ROOSTER: Stores [next] if it changed, in the sync's transaction.
  Future<void> _storeSyncContinuity(
    SyncTransportContinuity? before,
    SyncTransportContinuity next,
  ) async {
    if (before != null && before.sameAs(next)) {
      return;
    }
    await database.cacheCustomObject(
      SyncTransportContinuity.cacheKey,
      next.toJson(),
    );
  }

  /// ROOSTER: One Sliding Sync request, processed like a `/v3/sync`.
  Future<void> _innerSlidingSync(Duration? timeout) async {
    final transport = _slidingSync!;
    final previous = _syncContinuity;
    final continuity = previous ?? SyncTransportContinuity();
    final takingOver = continuity.transport != SyncTransport.slidingSync;
    if (takingOver) {
      // Taking over: a new connection, and the `/v3/sync` token to go on
      // from if `/v3/sync` comes back.
      continuity.legacySince = _prevBatch;
      transport.resetConnection();
    } else {
      // ROOSTER: T6.6, the transport already: announced once they are gone.
      await _dropThreadNotificationsForSlidingSync();
      _setSyncTransport(SyncTransport.slidingSync);
    }
    timeout ??= const Duration(seconds: 30);
    await ensureNotSoftLoggedOut(timeout * 2);
    if (!isLogged() || _disposed || _aborted) return;

    final waits = transport.waitsForNews;
    final request = transport.sync(timeout: timeout, setPresence: syncPresence);
    _currentSyncId = request.hashCode;
    onSyncStatus.add(SyncStatusUpdate(SyncStatus.waitingForResponse));
    final SlidingSyncResponse response;
    try {
      response = waits
          ? await request.timeout(timeout + const Duration(seconds: 10))
          : await request;
    } on SlidingSyncUnavailableException catch (e) {
      Logs().w('Sliding Sync refused (${e.reason}), back to /v3/sync');
      _slidingSyncFallbackReason = e.reason;
      _setSyncTransport(SyncTransport.v3);
      _slidingSync = null;
      _syncContinuity = continuity;
      _retryDelay = Future.value();
      return;
    } on MatrixException {
      rethrow;
    } catch (e) {
      throw SyncConnectionException(e);
    }
    onSyncStatus.add(SyncStatusUpdate(SyncStatus.processing));
    if (_currentSyncId != request.hashCode) {
      Logs().w('Current sync request ID has changed. Dropping this sync loop!');
      return;
    }

    final update = slidingSyncToSyncUpdate(
      response.json,
      userId: userID!,
      isJoinedRoom: (roomId) =>
          getRoomById(roomId)?.membership == Membership.join,
    );
    final delivered = [...?update.toDevice];
    continuity.dropRepeats(update, SyncTransport.slidingSync);
    final next = continuity.clone()
      ..pos = response.pos ?? transport.pos
      ..toDeviceSince = response.toDeviceNextBatch ?? transport.toDeviceSince;

    await userDeviceKeysLoading;
    await roomsLoading;
    await _accountDataLoading;
    _currentTransaction = database.transaction(() async {
      // A new connection cannot say which device lists changed before it.
      if (response.fromScratch) {
        await _markDeviceListsOutdated(_userDeviceKeys.keys);
      }
      await _keepTimelinesWithoutGap(update);
      if (takingOver) {
        // ROOSTER: T6.6, Sliding Sync answered: it is the transport now.
        await _dropThreadNotificationsForSlidingSync();
        _setSyncTransport(SyncTransport.slidingSync);
      }
      _quietSlidingSyncRooms = response.initialRooms;
      _syncWithoutThreadCounts = true;
      try {
        await _handleSync(update, direction: Direction.f);
      } finally {
        _quietSlidingSyncRooms = const {};
        _syncWithoutThreadCounts = false;
      }
      next.record(
        update,
        SyncTransport.slidingSync,
        delivered: delivered,
      );
      await _storeSyncContinuity(previous, next);
    });
    await runBenchmarked(
      'Process sync',
      () async => await _currentTransaction,
      update.itemCount,
    );
    if (_disposed || _aborted) return;
    transport.commit(response);
    _syncContinuity = next;
    // The session is past its first sync (notifications, connection
    // status). Only kept in memory: the stored token stays the `/v3` one.
    _prevBatch = transport.pos ?? _prevBatch;
    onSyncStatus.add(SyncStatusUpdate(SyncStatus.cleaningUp));
    // ignore: unawaited_futures
    database.deleteOldFiles(
      DateTime.now().subtract(Duration(days: 30)).millisecondsSinceEpoch,
    );
    await updateUserDeviceKeys();
    if (encryptionEnabled) {
      encryption?.onSync();
    }
    try {
      await processToDeviceQueue();
    } catch (_) {} // we want to dispose any errors this throws
    _retryDelay = Future.value();
    onSyncStatus.add(SyncStatusUpdate(SyncStatus.finished));
  }

  /// ROOSTER: The continuity of a `/v3/sync` request, or null when this
  /// account never could use Sliding Sync. Back from Sliding Sync, the
  /// request goes on from the `/v3` token it had before.
  SyncTransportContinuity? _legacySyncContinuity() {
    _setSyncTransport(SyncTransport.v3);
    final continuity = _syncContinuity ??
        (_slidingSyncAnnounced
            ? _syncContinuity = SyncTransportContinuity()
            : null);
    if (continuity?.transport == SyncTransport.slidingSync) {
      _prevBatch = continuity!.legacySince;
    }
    return continuity;
  }

  bool _backgroundSync = true;
  Future<void>? _currentSync;
  Future<void> _retryDelay = Future.value();

  bool get syncPending => _currentSync != null;

  /// Controls the background sync (automatically looping forever if turned on).
  /// If you use soft logout, you need to manually call
  /// `ensureNotSoftLoggedOut()` before doing any API request after setting
  /// the background sync to false, as the soft logout is handeld automatically
  /// in the sync loop.
  set backgroundSync(bool enabled) {
    _backgroundSync = enabled;
    if (_backgroundSync) {
      runInRoot(() async => _sync());
    }
  }

  /// Immediately start a sync and wait for completion.
  /// If there is an active sync already, wait for the active sync instead.
  Future<void> oneShotSync({Duration? timeout}) {
    return _sync(timeout: timeout);
  }

  /// Pass a timeout to set how long the server waits before sending an empty response.
  /// (Corresponds to the timeout param on the /sync request.)
  Future<void> _sync({Duration? timeout}) {
    final currentSync =
        _currentSync ??= _innerSync(timeout: timeout).whenComplete(() {
      _currentSync = null;
      if (_backgroundSync && isLogged() && !_disposed) {
        unawaited(_sync());
      }
    });
    return currentSync;
  }

  /// Presence that is set on sync.
  PresenceType? syncPresence;

  // ROOSTER: The filter the stored sync filter id was defined from, so a
  // session whose filter predates a change to [syncFilter] (Rooster asking
  // for per-thread unread counts, Matrix v1.4) defines the new one. Read
  // once per run.
  static const _definedSyncFilterCacheKey = 'rooster_defined_sync_filter';
  bool _syncFilterChecked = false;

  Future<void> _checkSyncFilter() async {
    final userID = this.userID;
    if (userID == null) return;
    // ROOSTER: Define the filter again when it is not the one stored. A
    // failure leaves the session on the filter it had, which still syncs,
    // and the next run tries again.
    final previousId = syncFilterId;
    if (previousId != null && !_syncFilterChecked) {
      _syncFilterChecked = true;
      try {
        final defined =
            await database.getCustomCacheObject(_definedSyncFilterCacheKey);
        if (defined?.content['filter'] != jsonEncode(syncFilter.toJson())) {
          await _defineSyncFilter(userID);
        }
      } catch (e, s) {
        Logs().w(
          'Unable to define the sync filter again; keeping $previousId',
          e,
          s,
        );
      }
    }
    if (syncFilterId == null) {
      await _defineSyncFilter(userID);
    }
    return;
  }

  Future<void> _defineSyncFilter(String userID) async {
    final syncFilterId = _syncFilterId = await defineFilter(userID, syncFilter);
    await database.storeSyncFilterId(syncFilterId);
    // ROOSTER: Remember what this id was defined from.
    _syncFilterChecked = true;
    await database.cacheCustomObject(
      _definedSyncFilterCacheKey,
      {'filter': jsonEncode(syncFilter.toJson())},
    );
  }

  // ROOSTER: The per-thread unread counts of every room, kept across
  // restarts. With `unread_thread_notifications` in the sync filter the
  // server leaves the threads out of a room's own counts, and no
  // `storeRoomUpdate` stores the per-thread ones (`DatabaseApi` cannot
  // change: another package implements it). So they go in the custom
  // cache when a sync changes them, and come back when the rooms are
  // loaded. Without this a room with unread thread replies looked read
  // after a restart, until a sync brought its counts again.
  static const _threadNotificationsCacheKey =
      'rooster_unread_thread_notifications';
  bool _threadNotificationsDirty = false;

  /// ROOSTER: Stores the rooms' per-thread unread counts as they are now.
  /// A sync that changes them does it on its own; call it after changing
  /// [Room.unreadThreadNotifications] by hand (a thread read locally).
  Future<void> storeUnreadThreadNotifications() async {
    _threadNotificationsDirty = false;
    try {
      await database.cacheCustomObject(_threadNotificationsCacheKey, {
        'rooms': {
          for (final room in rooms)
            if (room.unreadThreadNotifications.isNotEmpty)
              room.id: room.unreadThreadNotifications
                  .map((id, counts) => MapEntry(id, counts.toJson())),
        },
      });
    } catch (e, s) {
      // Tried again with the next sync.
      _threadNotificationsDirty = true;
      Logs().w('Unable to store the per-thread unread counts', e, s);
    }
  }

  Future<void> _restoreUnreadThreadNotifications() async {
    try {
      final stored =
          await database.getCustomCacheObject(_threadNotificationsCacheKey);
      final byRoom = stored?.content.tryGetMap<String, Object?>('rooms');
      if (byRoom == null) return;
      for (final room in _rooms) {
        final threads = byRoom.tryGetMap<String, Object?>(room.id);
        if (threads == null || room.membership != Membership.join) continue;
        room.unreadThreadNotifications = _normalizeThreadNotifications({
          for (final entry in threads.entries)
            if (entry.value case final Map<String, Object?> counts)
              entry.key: UnreadNotificationCounts.fromJson(counts),
        });
      }
    } catch (e, s) {
      Logs().w('Unable to restore the per-thread unread counts', e, s);
    }
  }

  // ROOSTER: MSC4354 sticky events (T5.2) are only handed out once by an
  // incremental sync: kept in the custom cache, so a restart still knows
  // who is in a call (MatrixRTC memberships are sticky events).
  static const _stickyEventsCacheKey = 'rooster_msc4354_sticky_events';
  bool _stickyEventsDirty = false;

  Future<void> _handleStickyEvents(Room room, List<MatrixEvent> sticky) async {
    for (final raw in sticky) {
      var event = Event.fromMatrixEvent(raw, room);
      if (event.type == EventTypes.Encrypted && encryptionEnabled) {
        try {
          event = await encryption!.decryptRoomEvent(event);
        } catch (e, s) {
          Logs().w('Unable to decrypt a sticky event', e, s);
        }
      }
      if (room.addStickyEvent(event)) _stickyEventsDirty = true;
    }
  }

  Future<void> _storeStickyEvents() async {
    _stickyEventsDirty = false;
    // Never by this machine's clock: one set hours ahead (Windows reading a
    // dual boot's UTC hardware clock as local time) forgot every sticky
    // event as it arrived. A room's are forgotten once long over by our
    // homeserver's own clock, as far as its sticky events there show it;
    // whoever reads the rest decides by their own clock (Rooster by the
    // homeserver's).
    final homeserver = userID?.domain;
    for (final room in rooms) {
      room.pruneStickyEvents(homeserver: homeserver);
    }
    try {
      await database.cacheCustomObject(_stickyEventsCacheKey, {
        'rooms': {
          for (final room in rooms)
            if (room.stickyEvents.isNotEmpty)
              room.id: [
                for (final event in room.stickyEvents) event.toJson(),
              ],
        },
      });
    } catch (e, s) {
      _stickyEventsDirty = true;
      Logs().w('Unable to store the sticky events', e, s);
    }
  }

  Future<void> _restoreStickyEvents() async {
    try {
      final stored = await database.getCustomCacheObject(_stickyEventsCacheKey);
      final byRoom = stored?.content.tryGetMap<String, Object?>('rooms');
      if (byRoom == null) return;
      for (final room in _rooms) {
        for (final json in byRoom.tryGetList<Object?>(room.id) ?? const []) {
          if (json is! Map) continue;
          room.addStickyEvent(
            Event.fromJson(Map<String, Object?>.from(json), room),
          );
        }
      }
    } catch (e, s) {
      Logs().w('Unable to restore the sticky events', e, s);
    }
  }

  Future<void>? _handleSoftLogoutFuture;

  Future<void> _handleSoftLogout() async {
    final onSoftLogout = this.onSoftLogout;
    if (onSoftLogout == null) {
      await logout();
      return;
    }

    _handleSoftLogoutFuture ??= () async {
      onLoginStateChanged.add(LoginState.softLoggedOut);
      try {
        await onSoftLogout(this);
        onLoginStateChanged.add(LoginState.loggedIn);
      } catch (e, s) {
        Logs().w('Unable to refresh session after soft logout', e, s);
        await logout();
        rethrow;
      }
    }();
    await _handleSoftLogoutFuture;
    _handleSoftLogoutFuture = null;
  }

  /// Checks if the token expires in under [expiresIn] time and calls the
  /// given `onSoftLogout()` if so. You have to provide `onSoftLogout` in the
  /// Client constructor. Otherwise this will do nothing.
  Future<void> ensureNotSoftLoggedOut([
    Duration expiresIn = const Duration(minutes: 1),
  ]) async {
    final tokenExpiresAt = accessTokenExpiresAt;
    if (onSoftLogout != null &&
        tokenExpiresAt != null &&
        tokenExpiresAt.difference(DateTime.now()) <= expiresIn) {
      await _handleSoftLogout();
    }
  }

  /// Pass a timeout to set how long the server waits before sending an empty response.
  /// (Corresponds to the timeout param on the /sync request.)
  Future<void> _innerSync({Duration? timeout}) async {
    await _retryDelay;
    _retryDelay = Future.delayed(Duration(seconds: syncErrorTimeoutSec));
    if (!isLogged() || _disposed || _aborted) return;
    try {
      if (_initLock) {
        Logs().d('Running sync while init isn\'t done yet, dropping request');
        return;
      }
      Object? syncError;

      // ROOSTER: Simplified Sliding Sync (MSC4186) where the server offers
      // it; else `/v3/sync`, going on from its own token.
      if (await _chooseSlidingSync()) {
        if (!isLogged() || _disposed || _aborted) return;
        await _innerSlidingSync(timeout);
        return;
      }
      final continuity = _legacySyncContinuity(); // ROOSTER

      // The timeout we send to the server for the sync loop. It says to the
      // server that we want to receive an empty sync response after this
      // amount of time if nothing happens.
      if (prevBatch != null) timeout ??= const Duration(seconds: 30);

      await ensureNotSoftLoggedOut(
        timeout == null ? const Duration(minutes: 1) : (timeout * 2),
      );

      await _checkSyncFilter();

      // ROOSTER: Matrix v1.16 MSC4222 — request `use_state_after=true` only
      // when the homeserver advertises Matrix >= v1.16.
      final useStateAfter = await _supportsUseStateAfter();
      if (!isLogged() || _disposed || _aborted) return;

      final syncRequest = sync(
        filter: syncFilterId,
        since: prevBatch,
        timeout: timeout?.inMilliseconds,
        setPresence: syncPresence,
        useStateAfter: useStateAfter ? true : null, // ROOSTER
      ).then((v) => Future<SyncUpdate?>.value(v)).catchError((e) {
        if (e is MatrixException) {
          syncError = e;
        } else {
          syncError = SyncConnectionException(e);
        }
        return null;
      });
      _currentSyncId = syncRequest.hashCode;
      onSyncStatus.add(SyncStatusUpdate(SyncStatus.waitingForResponse));

      // The timeout for the response from the server. If we do not set a sync
      // timeout (for initial sync) we give the server a longer time to
      // responde.
      final responseTimeout =
          timeout == null ? null : timeout + const Duration(seconds: 10);

      final syncResp = responseTimeout == null
          ? await syncRequest
          : await syncRequest.timeout(responseTimeout);

      onSyncStatus.add(SyncStatusUpdate(SyncStatus.processing));
      if (syncResp == null) throw syncError ?? 'Unknown sync error';
      if (_currentSyncId != syncRequest.hashCode) {
        Logs()
            .w('Current sync request ID has changed. Dropping this sync loop!');
        return;
      }

      final database = this.database;
      await userDeviceKeysLoading;
      await roomsLoading;
      await _accountDataLoading;
      // ROOSTER: The first `/v3/sync` after Sliding Sync drops what Sliding
      // Sync delivered already (to-device messages it had not acknowledged,
      // device lists it reported).
      final delivered = [...?syncResp.toDevice];
      final fromSlidingSync =
          continuity?.transport == SyncTransport.slidingSync;
      final checkKeys = continuity?.dropRepeats(syncResp, SyncTransport.v3);
      final next = continuity == null
          ? null
          : SyncTransportContinuity.fromJson(continuity.toJson());
      _currentTransaction = database.transaction(() async {
        // ROOSTER: An initial `/v3/sync` says no device list changes, and a
        // repeat after keys were downloaded may hide a newer change.
        if (fromSlidingSync) {
          await _markDeviceListsOutdated(
            prevBatch == null ? _userDeviceKeys.keys : checkKeys ?? const {},
          );
        }
        await _handleSync(syncResp, direction: Direction.f);
        if (prevBatch != syncResp.nextBatch) {
          await database.storePrevBatch(syncResp.nextBatch);
        }
        if (next != null) {
          // ROOSTER
          next.record(
            syncResp,
            SyncTransport.v3,
            delivered: delivered,
          );
          await _storeSyncContinuity(continuity, next);
        }
      });
      await runBenchmarked(
        'Process sync',
        () async => await _currentTransaction,
        syncResp.itemCount,
      );
      if (_disposed || _aborted) return;
      _prevBatch = syncResp.nextBatch;
      if (next != null) _syncContinuity = next; // ROOSTER
      onSyncStatus.add(SyncStatusUpdate(SyncStatus.cleaningUp));
      // ignore: unawaited_futures
      database.deleteOldFiles(
        DateTime.now().subtract(Duration(days: 30)).millisecondsSinceEpoch,
      );
      await updateUserDeviceKeys();
      if (encryptionEnabled) {
        encryption?.onSync();
      }

      // try to process the to_device queue
      try {
        await processToDeviceQueue();
      } catch (_) {} // we want to dispose any errors this throws

      _retryDelay = Future.value();
      onSyncStatus.add(SyncStatusUpdate(SyncStatus.finished));
    } on MatrixException catch (e, s) {
      onSyncStatus.add(
        SyncStatusUpdate(
          SyncStatus.error,
          error: SdkError(exception: e, stackTrace: s),
        ),
      );
      if (e.error == MatrixError.M_UNKNOWN_TOKEN) {
        if (e.raw.tryGet<bool>('soft_logout') == true) {
          Logs().w(
            'The user has been soft logged out! Calling client.onSoftLogout() if present.',
          );
          await _handleSoftLogout();
        } else {
          Logs().w('The user has been logged out!');
          await clear();
        }
      }
    } on SyncConnectionException catch (e, s) {
      Logs().w('Syncloop failed: Client has not connection to the server');
      onSyncStatus.add(
        SyncStatusUpdate(
          SyncStatus.error,
          error: SdkError(exception: e, stackTrace: s),
        ),
      );
    } catch (e, s) {
      if (!isLogged() || _disposed || _aborted) return;
      Logs().e('Error during processing events', e, s);
      onSyncStatus.add(
        SyncStatusUpdate(
          SyncStatus.error,
          error: SdkError(
            exception: e is Exception ? e : Exception(e),
            stackTrace: s,
          ),
        ),
      );
    }
  }

  /// Use this method only for testing utilities!
  Future<void> handleSync(SyncUpdate sync, {Direction? direction}) async {
    // ensure we don't upload keys because someone forgot to set a key count
    sync.deviceOneTimeKeysCount ??= {
      'signed_curve25519': encryption?.olmManager.maxNumberOfOneTimeKeys ?? 100,
    };
    await _handleSync(sync, direction: direction);
  }

  Future<void> _handleSync(SyncUpdate sync, {Direction? direction}) async {
    final syncToDevice = sync.toDevice;
    if (syncToDevice != null) {
      await _handleToDeviceEvents(syncToDevice);
    }

    if (sync.rooms != null) {
      final join = sync.rooms?.join;
      if (join != null) {
        await _handleRooms(join, direction: direction);
      }
      // We need to handle leave before invite. If you decline an invite and
      // then get another invite to the same room, Synapse will include the
      // room both in invite and leave. If you get an invite and then leave, it
      // will only be included in leave.
      final leave = sync.rooms?.leave;
      if (leave != null) {
        await _handleRooms(leave, direction: direction);
      }
      final invite = sync.rooms?.invite;
      if (invite != null) {
        await _handleRooms(invite, direction: direction);
      }
    }
    for (final newPresence in sync.presence ?? <Presence>[]) {
      final cachedPresence = CachedPresence.fromMatrixEvent(newPresence);
      // ignore: deprecated_member_use_from_same_package
      presences[newPresence.senderId] = cachedPresence;
      // ignore: deprecated_member_use_from_same_package
      onPresence.add(newPresence);
      onPresenceChanged.add(cachedPresence);
      await database.storePresence(newPresence.senderId, cachedPresence);
    }
    for (final newAccountData in sync.accountData ?? <BasicEvent>[]) {
      await database.storeAccountData(
        newAccountData.type,
        newAccountData.content,
      );
      accountData[newAccountData.type] = newAccountData;
      // ignore: deprecated_member_use_from_same_package
      onAccountData.add(newAccountData);

      if (newAccountData.type == EventTypes.PushRules) {
        _updatePushrules();
      }
    }

    final syncDeviceLists = sync.deviceLists;
    if (syncDeviceLists != null) {
      await _handleDeviceListsEvents(syncDeviceLists);
    }
    if (encryptionEnabled) {
      encryption?.handleDeviceOneTimeKeysCount(
        sync.deviceOneTimeKeysCount,
        sync.deviceUnusedFallbackKeyTypes,
      );
    }
    // ROOSTER: only sort rooms when sync actually brought room changes that
    // could affect ordering (skip ephemeral-only typing/receipt syncs).
    final syncRooms = sync.rooms;
    final hasRoomOrderChange = syncRooms != null &&
        ((syncRooms.invite?.isNotEmpty ?? false) ||
            (syncRooms.leave?.isNotEmpty ?? false) ||
            (syncRooms.join?.values.any((u) =>
                    (u.timeline?.events?.isNotEmpty ?? false) ||
                    (u.state?.isNotEmpty ?? false) ||
                    (u.stateAfter?.isNotEmpty ?? false) ||
                    u.unreadNotifications != null ||
                    (u.accountData?.isNotEmpty ?? false)) ??
                false));
    if (hasRoomOrderChange) {
      _sortRooms();
    }
    // ROOSTER: flush coalesced Megolm index updates before closing sync tx.
    await encryption?.flushDirtySessionIndexes();
    // ROOSTER: keep the per-thread unread counts this sync changed.
    if (_threadNotificationsDirty) await storeUnreadThreadNotifications();
    // ROOSTER: and the sticky events it brought (T5.2).
    if (_stickyEventsDirty) await _storeStickyEvents();
    onSync.add(sync);
  }

  Future<void> _handleDeviceListsEvents(DeviceListsUpdate deviceLists) async {
    if (deviceLists.changed is List) {
      for (final userId in deviceLists.changed ?? []) {
        final userKeys = _userDeviceKeys[userId];
        if (userKeys != null) {
          userKeys.outdated = true;
          await database.storeUserDeviceKeysInfo(userId, true);
        }
      }
      for (final userId in deviceLists.left ?? []) {
        if (_userDeviceKeys.containsKey(userId)) {
          _userDeviceKeys.remove(userId);
          _trackedUserIds?.remove(userId);
        }
      }
    }
  }

  Future<void> _handleToDeviceEvents(List<BasicEventWithSender> events) async {
    final Map<String, List<String>> roomsWithNewKeyToSessionId = {};
    final List<ToDeviceEvent> callToDeviceEvents = [];
    for (final event in events) {
      var toDeviceEvent = ToDeviceEvent.fromJson(event.toJson());
      Logs().v('Got to_device event of type ${toDeviceEvent.type}');
      if (encryptionEnabled) {
        if (toDeviceEvent.type == EventTypes.Encrypted) {
          toDeviceEvent = await encryption!.decryptToDeviceEvent(toDeviceEvent);
          Logs().v('Decrypted type is: ${toDeviceEvent.type}');

          /// collect new keys so that we can find those events in the decryption queue
          if (toDeviceEvent.type == EventTypes.ForwardedRoomKey ||
              toDeviceEvent.type == EventTypes.RoomKey) {
            final roomId = event.content['room_id'];
            final sessionId = event.content['session_id'];
            if (roomId is String && sessionId is String) {
              (roomsWithNewKeyToSessionId[roomId] ??= []).add(sessionId);
            }
          }
        }
        await encryption?.handleToDeviceEvent(toDeviceEvent);
      }
      if (toDeviceEvent.type.startsWith(CallConstants.callEventsRegxp)) {
        callToDeviceEvents.add(toDeviceEvent);
      }
      onToDeviceEvent.add(toDeviceEvent);
    }

    if (callToDeviceEvents.isNotEmpty) {
      onCallEvents.add(callToDeviceEvents);
    }

    // emit updates for all events in the queue
    for (final entry in roomsWithNewKeyToSessionId.entries) {
      final roomId = entry.key;
      final sessionIds = entry.value;

      final room = getRoomById(roomId);
      if (room != null) {
        final events = <Event>[];
        for (final event in _eventsPendingDecryption) {
          if (event.event.room.id != roomId) continue;
          if (!sessionIds.contains(
            event.event.content.tryGet<String>('session_id'),
          )) {
            continue;
          }

          final decryptedEvent =
              await encryption!.decryptRoomEvent(event.event);
          if (decryptedEvent.type != EventTypes.Encrypted) {
            events.add(decryptedEvent);
          }
        }

        await _handleRoomEvents(
          room,
          events,
          EventUpdateType.decryptedTimelineQueue,
        );

        _eventsPendingDecryption.removeWhere(
          (e) => events.any(
            (decryptedEvent) =>
                decryptedEvent.content['event_id'] ==
                e.event.content['event_id'],
          ),
        );
      }
    }
    _eventsPendingDecryption.removeWhere((e) => e.timedOut);
  }

  Future<void> _handleRooms(
    Map<String, SyncRoomUpdate> rooms, {
    Direction? direction,
  }) async {
    var handledRooms = 0;
    for (final entry in rooms.entries) {
      onSyncStatus.add(
        SyncStatusUpdate(
          SyncStatus.processing,
          progress: ++handledRooms / rooms.length,
        ),
      );
      final id = entry.key;
      final syncRoomUpdate = entry.value;

      // ROOSTER: track whether this room was already joined before this sync so
      // ephemeral-only updates (typing/receipts) do not rewrite room_data.
      final existingRoom = getRoomById(id);
      final wasAlreadyJoined =
          existingRoom != null && existingRoom.membership == Membership.join;

      final room = await _updateRoomsByRoomUpdate(id, syncRoomUpdate);

      // Is the timeline limited? Then all previous messages should be
      // removed from the database!
      if (syncRoomUpdate is JoinedRoomUpdate &&
          syncRoomUpdate.timeline?.limited == true) {
        await database.deleteTimelineForRoom(id);
        room.lastEvent = null;
      }

      final timelineUpdateType = direction != null
          ? (direction == Direction.b
              ? EventUpdateType.history
              : EventUpdateType.timeline)
          : EventUpdateType.timeline;

      /// Handle now all room events and save them in the database
      if (syncRoomUpdate is JoinedRoomUpdate) {
        final rawState = syncRoomUpdate.state;
        // ROOSTER: Keep legacy `state` before timeline for < v1.16 servers.
        final state = rawState != null && rawState.isNotEmpty
            ? await _filterStateEventsForDirection(room, rawState, direction)
            : null;

        if (state != null && state.isNotEmpty) {
          await _handleRoomEvents(
            room,
            state,
            EventUpdateType.state,
          );
        }

        // ROOSTER: Matrix v1.16 MSC4222 — apply `state_after` AFTER timeline
        // events so room state reflects the end of the timeline. With it in
        // the update, even empty, room state comes from it alone: the timeline
        // may carry a state event that lost state resolution.
        final rawStateAfter = syncRoomUpdate.stateAfter;

        final timelineEvents = syncRoomUpdate.timeline?.events;
        if (timelineEvents != null && timelineEvents.isNotEmpty) {
          await _handleRoomEvents(
            room,
            timelineEvents,
            timelineUpdateType,
            updateState: rawStateAfter == null, // ROOSTER
          );
        }

        final stateAfter = rawStateAfter != null && rawStateAfter.isNotEmpty
            ? await _filterStateEventsForDirection(
                room,
                rawStateAfter,
                direction,
              )
            : null;
        if (stateAfter != null && stateAfter.isNotEmpty) {
          await _handleRoomEvents(
            room,
            stateAfter,
            EventUpdateType.state,
          );
        }

        final ephemeral = syncRoomUpdate.ephemeral;
        if (ephemeral != null && ephemeral.isNotEmpty) {
          // TODO: This method seems to be comperatively slow for some updates
          await _handleEphemerals(
            room,
            ephemeral,
          );
        }

        final accountData = syncRoomUpdate.accountData;
        if (accountData != null && accountData.isNotEmpty) {
          for (final event in accountData) {
            await database.storeRoomAccountData(room.id, event);
            room.roomAccountData[event.type] = event;
          }
        }

        // ROOSTER: MSC4354 sticky events (T5.2), from `/v3/sync` and
        // Sliding Sync alike (the hydration puts them in the same place).
        final sticky = syncRoomUpdate.sticky;
        if (sticky != null && direction != Direction.b) {
          await _handleStickyEvents(room, sticky);
        }
      }

      if (syncRoomUpdate is LeftRoomUpdate) {
        // ROOSTER: Apply legacy `state` before timeline events, and Matrix
        // v1.16 MSC4222 `state_after` after timeline events.
        final rawState = syncRoomUpdate.state;
        final state = rawState != null && rawState.isNotEmpty
            ? await _filterStateEventsForDirection(room, rawState, direction)
            : null;
        if (state != null && state.isNotEmpty) {
          await _handleRoomEvents(
            room,
            state,
            EventUpdateType.state,
            store: false,
          );
        }
        final rawStateAfter = syncRoomUpdate.stateAfter;
        final timelineEvents = syncRoomUpdate.timeline?.events;
        if (timelineEvents != null && timelineEvents.isNotEmpty) {
          await _handleRoomEvents(
            room,
            timelineEvents,
            timelineUpdateType,
            store: false,
            updateState: rawStateAfter == null, // ROOSTER
          );
        }
        final stateAfter = rawStateAfter != null && rawStateAfter.isNotEmpty
            ? await _filterStateEventsForDirection(
                room,
                rawStateAfter,
                direction,
              )
            : null;
        if (stateAfter != null && stateAfter.isNotEmpty) {
          await _handleRoomEvents(
            room,
            stateAfter,
            EventUpdateType.state,
            store: false,
          );
        }
        final accountData = syncRoomUpdate.accountData;
        if (accountData != null && accountData.isNotEmpty) {
          for (final event in accountData) {
            room.roomAccountData[event.type] = event;
          }
        }
      }

      if (syncRoomUpdate is InvitedRoomUpdate) {
        final state = syncRoomUpdate.inviteState;
        if (state != null && state.isNotEmpty) {
          await _handleRoomEvents(room, state, EventUpdateType.inviteState);
        }
      }
      if (syncRoomUpdate is LeftRoomUpdate && getRoomById(id) == null) {
        Logs().d('Skip store LeftRoomUpdate for unknown room', id);
        continue;
      }

      if (syncRoomUpdate is JoinedRoomUpdate &&
          (room.lastEvent?.type == EventTypes.refreshingLastEvent ||
              (syncRoomUpdate.timeline?.limited == true &&
                  room.lastEvent == null))) {
        room.lastEvent = Event(
          originServerTs:
              syncRoomUpdate.timeline?.events?.firstOrNull?.originServerTs ??
                  DateTime.now(),
          type: EventTypes.refreshingLastEvent,
          content: {'body': 'Refreshing last event...'},
          room: room,
          eventId: generateUniqueTransactionId(),
          senderId: userID!,
        );
        runInRoot(room.refreshLastEvent);
      }

      // ROOSTER: skip full room_data JSON round-trip and DB write when a
      // JoinedRoomUpdate only carried ephemeral/accountData/sticky events.
      final skipRoomStore = wasAlreadyJoined &&
          syncRoomUpdate is JoinedRoomUpdate &&
          (syncRoomUpdate.timeline?.events?.isEmpty ?? true) &&
          syncRoomUpdate.timeline?.prevBatch == null &&
          syncRoomUpdate.timeline?.limited != true &&
          syncRoomUpdate.unreadNotifications == null &&
          syncRoomUpdate.summary == null &&
          (syncRoomUpdate.state?.isEmpty ?? true) &&
          (syncRoomUpdate.stateAfter?.isEmpty ?? true) &&
          room.lastEvent?.type != EventTypes.refreshingLastEvent;

      if (!skipRoomStore) {
        await database.storeRoomUpdate(
            id, syncRoomUpdate, room.lastEvent, this);
      }
    }
  }

  Future<void> _handleEphemerals(Room room, List<BasicEvent> events) async {
    final List<ReceiptEventContent> receipts = [];

    for (final event in events) {
      room.setEphemeral(event);

      // Receipt events are deltas between two states. We will create a
      // fake room account data event for this and store the difference
      // there.
      if (event.type != 'm.receipt') continue;

      receipts.add(ReceiptEventContent.fromJson(event.content));
    }

    if (receipts.isNotEmpty) {
      final receiptStateContent = room.receiptState;

      for (final e in receipts) {
        await receiptStateContent.update(e, room);
      }

      await database.storeLatestReceiptState(room.id, receiptStateContent);
      room.receiptState = receiptStateContent;
    }
  }

  /// Stores event that came down /sync but didn't get decrypted because of missing keys yet.
  final List<_EventPendingDecryption> _eventsPendingDecryption = [];

  Future<void> _handleRoomEvents(
    Room room,
    List<StrippedStateEvent> events,
    EventUpdateType type, {
    bool store = true,
    // ROOSTER: false for a timeline that came with `state_after` (Matrix
    // v1.16): its state events are shown, and do not change room state, in
    // memory or in the database.
    bool updateState = true,
  }) async {
    // Calling events can be omitted if they are outdated from the same sync. So
    // we collect them first before we handle them.
    final callEvents = <Event>[];

    for (var event in events) {
      if (event.type == EventTypes.Encryption) {
        // The client must ignore any new m.room.encryption event to prevent
        // man-in-the-middle attacks!
        if ((room.encrypted &&
            event.content.tryGet<String>('algorithm') !=
                room
                    .getState(EventTypes.Encryption)
                    ?.content
                    .tryGet<String>('algorithm'))) {
          Logs().wtf(
            'Received an `m.room.encryption` event in a room, where encryption is already enabled! This event must be ignored as it could be an attack!',
            jsonEncode(event.toJson()),
          );
          continue;
        } else {
          // Encryption has been enabled in a room -> Reset tracked user IDs so
          // sync they can be calculated again.
          Logs().i('End to end encryption enabled in', room.id);
          _trackedUserIds = null;
        }
      }

      if (event is MatrixEvent &&
          event.type == EventTypes.Encrypted &&
          encryptionEnabled) {
        event = await encryption!.decryptRoomEvent(
          Event.fromMatrixEvent(event, room),
          updateType: type,
        );

        if (event.type == EventTypes.Encrypted) {
          // if the event failed to decrypt, add it to the queue
          _eventsPendingDecryption.add(
            _EventPendingDecryption(Event.fromMatrixEvent(event, room)),
          );
        }
      }

      // Any kind of member change? We should invalidate the profile then:
      if (event.type == EventTypes.RoomMember) {
        final userId = event.stateKey;
        if (userId != null) {
          // We do not re-request the profile here as this would lead to
          // an unknown amount of network requests as we never know how many
          // member change events can come down in a single sync update.
          await database.markUserProfileAsOutdated(userId);
          onUserProfileUpdate.add(userId);
        }
      }

      if (event.type == EventTypes.Message &&
          !room.isDirectChat &&
          event is MatrixEvent &&
          room.getState(EventTypes.RoomMember, event.senderId) == null) {
        // In order to correctly render room list previews we need to fetch the member from the database
        final user = await database.getUser(event.senderId, room);
        if (user != null) {
          room.setState(user);
        }
      }
      await _updateRoomsByEventUpdate(
        room,
        event,
        type,
        updateState: updateState, // ROOSTER
      );
      if (store) {
        // ROOSTER: a database stores a timeline event that has a state key as
        // room state too, so one that must not change room state is handed
        // over as a [_TimelineOnlyEvent].
        final stateKey = event.stateKey;
        await database.storeEventUpdate(
          room.id,
          !updateState && stateKey != null && event is MatrixEvent
              ? _TimelineOnlyEvent(Event.fromMatrixEvent(event, room), stateKey)
              : event,
          type,
          this,
        );
      }
      if (event is MatrixEvent && encryptionEnabled) {
        await encryption?.handleEventUpdate(
          Event.fromMatrixEvent(event, room),
          type,
        );
      }

      // ignore: deprecated_member_use_from_same_package
      onEvent.add(
        // ignore: deprecated_member_use_from_same_package
        EventUpdate(
          roomID: room.id,
          type: type,
          content: event.toJson(),
        ),
      );
      if (event is MatrixEvent) {
        final timelineEvent = Event.fromMatrixEvent(event, room);
        switch (type) {
          case EventUpdateType.timeline:
            // A message that reached the room under a transaction id: // ROOSTER
            // the file kept to send it again is let go (the server may // ROOSTER
            // have it although our PUT /send failed). // ROOSTER
            final txid = timelineEvent.transactionId; // ROOSTER
            if (txid != null && timelineEvent.eventId != txid) {
              // ROOSTER
              room.forgetFileSend(txid); // ROOSTER
            } // ROOSTER
            onTimelineEvent.add(timelineEvent);
            if (_announcesNewEvents(room) && // ROOSTER
                timelineEvent.senderId != userID &&
                _hasUnreadToAnnounce(room) && // ROOSTER
                pushruleEvaluator.match(timelineEvent).notify) {
              onNotification.add(timelineEvent);
            }
            break;
          case EventUpdateType.history:
            onHistoryEvent.add(timelineEvent);
            break;
          default:
            break;
        }
      }

      // Trigger local notification for a new invite:
      if (_announcesNewEvents(room) && // ROOSTER
          type == EventUpdateType.inviteState &&
          event.type == EventTypes.RoomMember &&
          event.stateKey == userID) {
        onNotification.add(
          Event(
            type: event.type,
            eventId: 'invite_for_${room.id}',
            senderId: event.senderId,
            originServerTs: DateTime.now(),
            stateKey: event.stateKey,
            content: event.content,
            room: room,
          ),
        );
      }

      if (_announcesNewEvents(room) && // ROOSTER
          (type == EventUpdateType.timeline ||
              type == EventUpdateType.decryptedTimelineQueue)) {
        if (event is MatrixEvent &&
            (event.type.startsWith(CallConstants.callEventsRegxp))) {
          final callEvent = Event.fromMatrixEvent(event, room);
          callEvents.add(callEvent);
        }
      }
    }
    if (callEvents.isNotEmpty) {
      onCallEvents.add(callEvents);
    }
  }

  /// ROOSTER: The server counts unread messages of threads apart from the
  /// room's own (we ask it to, `unread_thread_notifications`), so a mention in
  /// a thread of a room otherwise read never notified.
  static bool _hasUnreadToAnnounce(Room room) =>
      room.notificationCount > 0 ||
      room.unreadThreadNotifications.values
          .any((counts) => (counts.notificationCount ?? 0) > 0);

  /// stores when we last checked for stale calls
  DateTime lastStaleCallRun = DateTime(0);

  Future<Room> _updateRoomsByRoomUpdate(
    String roomId,
    SyncRoomUpdate chatUpdate,
  ) async {
    // Update the chat list item.
    // Search the room in the rooms
    // ROOSTER: O(1) lookup via _roomsById instead of O(R) rooms.indexWhere.
    if (_roomsById.length != _rooms.length) {
      _rebuildRoomsIndex();
    }
    final existing = _roomsById[roomId];
    final found = existing != null;
    final membership = chatUpdate is LeftRoomUpdate
        ? Membership.leave
        : chatUpdate is InvitedRoomUpdate
            ? Membership.invite
            : Membership.join;

    final room = found
        ? existing
        : (chatUpdate is JoinedRoomUpdate
            ? Room(
                id: roomId,
                membership: membership,
                prev_batch: chatUpdate.timeline?.prevBatch,
                highlightCount:
                    chatUpdate.unreadNotifications?.highlightCount ?? 0,
                notificationCount:
                    chatUpdate.unreadNotifications?.notificationCount ?? 0,
                unreadThreadNotifications: _normalizeThreadNotifications(
                  // ROOSTER
                  chatUpdate.unreadThreadNotifications, // ROOSTER
                ), // ROOSTER
                summary: chatUpdate.summary,
                client: this,
              )
            : Room(id: roomId, membership: membership, client: this));

    // Does the chat already exist in the list rooms?
    if (!found && membership != Membership.leave) {
      // Check if the room is not in the rooms in the invited list
      if (_archivedRooms.isNotEmpty) {
        _archivedRooms.removeWhere((archive) => archive.room.id == roomId);
      }
      final position = membership == Membership.invite ? 0 : rooms.length;
      // Add the new chat to the list
      rooms.insert(position, room);
      _roomsById[roomId] = room; // ROOSTER
      // ROOSTER
      if (room.unreadThreadNotifications.isNotEmpty) {
        _threadNotificationsDirty = true;
      }
    }
    // If the membership is "leave" then remove the item and stop here
    else if (found && membership == Membership.leave) {
      rooms.remove(existing);
      _roomsById.remove(roomId); // ROOSTER
      // ROOSTER
      if (room.unreadThreadNotifications.isNotEmpty) {
        _threadNotificationsDirty = true;
      }

      // in order to keep the archive in sync, add left room to archive
      if (chatUpdate is LeftRoomUpdate) {
        await _storeArchivedRoom(room.id, chatUpdate, leftRoom: room);
      }
    }
    // Update notification, highlight count and/or additional information
    else if (found &&
        chatUpdate is JoinedRoomUpdate &&
        (room.membership != membership ||
            room.notificationCount !=
                (chatUpdate.unreadNotifications?.notificationCount ?? 0) ||
            room.highlightCount !=
                (chatUpdate.unreadNotifications?.highlightCount ?? 0) ||
            // ROOSTER: or the per-thread counts change.
            (!_syncWithoutThreadCounts &&
                _threadNotificationsChange(room, chatUpdate)) ||
            chatUpdate.summary != null ||
            chatUpdate.timeline?.prevBatch != null)) {
      /// 1. [InvitedRoomUpdate] doesn't have prev_batch, so we want to set it in case
      ///    the room first appeared in sync update when membership was invite.
      /// 2. We also reset the prev_batch if the timeline is limited.
      if (room.membership == Membership.invite ||
          chatUpdate.timeline?.limited == true) {
        room.prev_batch = chatUpdate.timeline?.prevBatch;
      }
      room.membership = membership;

      if (chatUpdate.unreadNotifications != null) {
        room.notificationCount =
            chatUpdate.unreadNotifications?.notificationCount ?? 0;
        room.highlightCount =
            chatUpdate.unreadNotifications?.highlightCount ?? 0;
      }

      // ROOSTER: Per-thread unread counts from /sync (v1.4) replace the ones
      // we hold, so a thread the server left out is no longer counted.
      // A Sliding Sync update has no per-thread counts (MSC4186): it says
      // nothing about them.
      if (!_syncWithoutThreadCounts &&
          _carriesThreadNotifications(chatUpdate)) {
        if (_threadNotificationsChange(room, chatUpdate)) {
          _threadNotificationsDirty = true;
        }
        room.unreadThreadNotifications =
            _normalizeThreadNotifications(chatUpdate.unreadThreadNotifications);
      }

      final summary = chatUpdate.summary;
      if (summary != null) {
        final roomSummaryJson = room.summary.toJson()..addAll(summary.toJson());
        room.summary = RoomSummary.fromJson(roomSummaryJson);
      }
      // ignore: deprecated_member_use_from_same_package
      room.onUpdate.add(room.id);
      if ((chatUpdate.timeline?.limited ?? false) &&
          requestHistoryOnLimitedTimeline) {
        Logs().v(
          'Limited timeline for ${room.id} request history now',
        );
        runInRoot(room.requestHistory);
      }
    }
    return room;
  }

  Future<void> _updateRoomsByEventUpdate(
    Room room,
    StrippedStateEvent eventUpdate,
    EventUpdateType type, {
    bool updateState = true, // ROOSTER
  }) async {
    if (type == EventUpdateType.history) return;

    switch (type) {
      case EventUpdateType.inviteState:
        room.setState(eventUpdate);
        break;
      case EventUpdateType.state:
      case EventUpdateType.timeline:
        if (eventUpdate is! MatrixEvent) {
          Logs().wtf(
            'Passed in a ${eventUpdate.runtimeType} with $type to _updateRoomsByEventUpdate(). This should never happen!',
          );
          assert(eventUpdate is! MatrixEvent);
          return;
        }
        final event = Event.fromMatrixEvent(eventUpdate, room);

        // Update the room state:
        final stateKey = event.stateKey;
        if (stateKey != null &&
            updateState && // ROOSTER
            (!room.partial || importantStateEvents.contains(event.type))) {
          room.setState(event);

          if (room.encrypted &&
              event.type == EventTypes.RoomMember &&
              {'join', 'invite'}
                  .contains(event.content.tryGet<String>('membership'))) {
            // New members should be added to the tracked user IDs for encryption:
            _trackedUserIds?.add(stateKey);
          }
        }

        if (type != EventUpdateType.timeline) break;

        // Is this event redacting the last event?
        if (event.type == EventTypes.Redaction &&
            ({
              room.lastEvent?.eventId,
            }.contains(
              event.redacts ?? event.content.tryGet<String>('redacts'),
            ))) {
          room.lastEvent?.setRedactionEvent(event);
          break;
        }
        // Is this event redacting the last event which is a edited event.
        final relationshipEventId = room.lastEvent?.relationshipEventId;
        if (relationshipEventId != null &&
            relationshipEventId ==
                (event.redacts ?? event.content.tryGet<String>('redacts')) &&
            event.type == EventTypes.Redaction &&
            room.lastEvent?.relationshipType == RelationshipTypes.edit) {
          final originalEvent = await database.getEventById(
                relationshipEventId,
                room,
              ) ??
              room.lastEvent;
          // Manually remove the data as it's already in cache until relogin.
          originalEvent?.setRedactionEvent(event);
          room.lastEvent = originalEvent;
          break;
        }

        // Is this event an edit of the last event? Otherwise ignore it.
        if (event.relationshipType == RelationshipTypes.edit) {
          if (event.relationshipEventId == room.lastEvent?.eventId ||
              (room.lastEvent?.relationshipType == RelationshipTypes.edit &&
                  event.relationshipEventId ==
                      room.lastEvent?.relationshipEventId)) {
            room.lastEvent = event;
          }
          break;
        }

        // Is this event of an important type for the last event?
        if (!roomPreviewLastEvents.contains(event.type)) break;

        // Event is a valid new lastEvent:
        room.lastEvent = event;

        break;
      case EventUpdateType.history:
      case EventUpdateType.decryptedTimelineQueue:
        break;
    }
    // ignore: deprecated_member_use_from_same_package
    room.onUpdate.add(room.id);
  }

  bool _sortLock = false;

  /// If `true` then unread rooms are pinned at the top of the room list.
  bool pinUnreadRooms;

  /// If `true` then unread rooms are pinned at the top of the room list.
  bool pinInvitedRooms;

  /// The compare function how the rooms should be sorted internally. By default
  /// rooms are sorted by timestamp of the last m.room.message event or the last
  /// event if there is no known message.
  RoomSorter get sortRoomsBy => (a, b) {
        if (pinInvitedRooms &&
            a.membership != b.membership &&
            [a.membership, b.membership].any((m) => m == Membership.invite)) {
          return a.membership == Membership.invite ? -1 : 1;
        } else if (a.isFavourite != b.isFavourite) {
          return a.isFavourite ? -1 : 1;
        } else if (pinUnreadRooms &&
            a.notificationCount != b.notificationCount) {
          return b.notificationCount.compareTo(a.notificationCount);
        } else {
          return b.latestEventReceivedTime.millisecondsSinceEpoch
              .compareTo(a.latestEventReceivedTime.millisecondsSinceEpoch);
        }
      };

  void _sortRooms() {
    if (_sortLock || rooms.length < 2) return;
    _sortLock = true;
    rooms.sort(sortRoomsBy);
    _sortLock = false;
  }

  Future? userDeviceKeysLoading;
  Future? roomsLoading;
  Future? _accountDataLoading;
  Future? _discoveryDataLoading;
  Future? firstSyncReceived;

  Future? get accountDataLoading => _accountDataLoading;

  Future? get wellKnownLoading => _discoveryDataLoading;

  /// A map of known device keys per user.
  Map<String, DeviceKeysList> get userDeviceKeys => _userDeviceKeys;
  Map<String, DeviceKeysList> _userDeviceKeys = {};

  /// A list of all not verified and not blocked device keys. Clients should
  /// display a warning if this list is not empty and suggest the user to
  /// verify or block those devices.
  List<DeviceKeys> get unverifiedDevices {
    final userId = userID;
    if (userId == null) return [];
    return userDeviceKeys[userId]
            ?.deviceKeys
            .values
            .where((deviceKey) => !deviceKey.verified && !deviceKey.blocked)
            .toList() ??
        [];
  }

  /// Gets user device keys by its curve25519 key. Returns null if it isn't found
  DeviceKeys? getUserDeviceKeysByCurve25519Key(String senderKey) {
    for (final user in userDeviceKeys.values) {
      final device = user.deviceKeys.values
          .firstWhereOrNull((e) => e.curve25519Key == senderKey);
      if (device != null) {
        return device;
      }
    }
    return null;
  }

  Future<Set<String>> _getUserIdsInEncryptedRooms() async {
    final userIds = <String>{};
    for (final room in rooms) {
      if (room.encrypted && room.membership == Membership.join) {
        try {
          final userList = await room.requestParticipants(
            [Membership.join, Membership.invite],
            true,
          );
          userIds.addAll(userList.map((user) => user.id));
        } catch (e, s) {
          Logs().e('[E2EE] Failed to fetch participants', e, s);
        }
      }
    }
    return userIds;
  }

  final Map<String, DateTime> _keyQueryFailures = {};

  /// These are the user IDs we share an encrypted room with and need to track
  /// the devices from, cached here for performance reasons.
  /// It gets initialized after the first sync of every
  /// instance and then updated on member changes or sync device changes.
  Set<String>? _trackedUserIds;

  /// When [updateStaleUserDeviceKeys] last asked for a user's devices // ROOSTER
  /// and the homeserver did not answer for them. // ROOSTER
  final Map<String, DateTime> _unansweredKeyQueries = {}; // ROOSTER

  /// How long a room key waits for [updateStaleUserDeviceKeys]' query: // ROOSTER
  /// past it, the key goes to the devices known, as when the query fails, // ROOSTER
  /// and the answer that comes later counts for the next send. 10 s is // ROOSTER
  /// what the query itself lets the homeserver wait for other servers. // ROOSTER
  Duration staleDeviceKeysTimeout = const Duration(seconds: 10); // ROOSTER

  /// Brings the device lists of [userIds] up to date before a room key // ROOSTER
  /// goes out to them: those never queried, or marked outdated by a sync, // ROOSTER
  /// are queried now, and the caller waits for the answer. A room key // ROOSTER
  /// shared before it would leave out, for good, the devices of whoever // ROOSTER
  /// just came in (the sync's own query runs after the sync that brought // ROOSTER
  /// them, and nothing waits for it). Only those users are queried. One // ROOSTER
  /// whose homeserver failed is not asked again at each send for 5 min, // ROOSTER
  /// as in the sync's query, nor one left unanswered for 1 min. // ROOSTER
  Future<void> updateStaleUserDeviceKeys(Iterable<String> userIds) async {
    // ROOSTER
    bool stale(String userId) {
      // ROOSTER
      if (_userDeviceKeys[userId]?.outdated == false) return false; // ROOSTER
      final now = DateTime.now(); // ROOSTER
      final failure = _keyQueryFailures[userId.domain]; // ROOSTER
      if (failure != null && // ROOSTER
          now.subtract(const Duration(minutes: 5)).isBefore(failure)) {
        // ROOSTER
        return false; // ROOSTER
      } // ROOSTER
      final unanswered = _unansweredKeyQueries[userId]; // ROOSTER
      return unanswered == null || // ROOSTER
          now
              .subtract(const Duration(minutes: 1))
              .isAfter(unanswered); // ROOSTER
    } // ROOSTER

    final users = userIds.where(stale).toSet(); // ROOSTER
    if (users.isEmpty || !isLogged()) return; // ROOSTER
    await updateUserDeviceKeys(
      // ROOSTER
      additionalUsers: users, // ROOSTER
      onlyAdditionalUsers: true, // ROOSTER
    ).timeout(staleDeviceKeysTimeout, onTimeout: () {}); // ROOSTER
    for (final userId in users) {
      // ROOSTER
      if (stale(userId)) {
        // ROOSTER
        _unansweredKeyQueries[userId] = DateTime.now(); // ROOSTER
      } else {
        // ROOSTER
        _unansweredKeyQueries.remove(userId); // ROOSTER
      } // ROOSTER
    } // ROOSTER
  } // ROOSTER

  /// [onlyAdditionalUsers] queries [additionalUsers] alone, not the // ROOSTER
  /// outdated lists of every tracked user, and drops no one. // ROOSTER
  Future<void> updateUserDeviceKeys({
    // ROOSTER
    Set<String>? additionalUsers, // ROOSTER
    bool onlyAdditionalUsers = false, // ROOSTER
  }) async {
    // ROOSTER
    try {
      final database = this.database;
      if (!isLogged()) return;
      final dbActions = <Future<dynamic> Function()>[];
      final trackedUserIds = onlyAdditionalUsers // ROOSTER
          ? (_trackedUserIds ?? <String>{}) // ROOSTER
          : _trackedUserIds ??= await _getUserIdsInEncryptedRooms(); // ROOSTER
      if (!isLogged()) {
        // For the case we get logged out while `_getUserIdsInEncryptedRooms()`
        // was already started.
        _trackedUserIds = null;
        return;
      }
      trackedUserIds.add(userID!);
      if (additionalUsers != null) trackedUserIds.addAll(additionalUsers);

      // Remove all userIds we no longer need to track the devices of.
      if (!onlyAdditionalUsers) {
        // ROOSTER
        _userDeviceKeys.removeWhere(
          // ROOSTER
          (String userId, v) => !trackedUserIds.contains(userId), // ROOSTER
        ); // ROOSTER
      } // ROOSTER

      // Check if there are outdated device key lists. Add it to the set.
      final outdatedLists = <String, List<String>>{};
      for (final userId in (additionalUsers ?? <String>[])) {
        outdatedLists[userId] = [];
      }
      // The tracked lists are the sync's own query's to update. // ROOSTER
      for (final userId in onlyAdditionalUsers ? <String>{} : trackedUserIds) {
        // ROOSTER
        final deviceKeysList =
            _userDeviceKeys[userId] ??= DeviceKeysList(userId, this);
        final failure = _keyQueryFailures[userId.domain];

        // deviceKeysList.outdated is not nullable but we have seen this error
        // in production: `Failed assertion: boolean expression must not be null`
        // So this could either be a null safety bug in Dart or a result of
        // using unsound null safety. The extra equal check `!= false` should
        // save us here.
        if (deviceKeysList.outdated != false &&
            (failure == null ||
                DateTime.now()
                    .subtract(Duration(minutes: 5))
                    .isAfter(failure))) {
          outdatedLists[userId] = [];
        }
      }

      if (outdatedLists.isNotEmpty) {
        // Request the missing device key lists from the server.
        final response = await queryKeys(outdatedLists, timeout: 10000);
        if (!isLogged()) return;

        final deviceKeys = response.deviceKeys;
        if (deviceKeys != null) {
          for (final rawDeviceKeyListEntry in deviceKeys.entries) {
            final userId = rawDeviceKeyListEntry.key;
            final userKeys =
                _userDeviceKeys[userId] ??= DeviceKeysList(userId, this);
            final oldKeys = Map<String, DeviceKeys>.from(userKeys.deviceKeys);
            // The new list goes in place whole, once made: a room key // ROOSTER
            // shared meanwhile (two queries can run at once) never sees a // ROOSTER
            // list half made. // ROOSTER
            final newKeys = <String, DeviceKeys>{}; // ROOSTER
            for (final rawDeviceKeyEntry
                in rawDeviceKeyListEntry.value.entries) {
              final deviceId = rawDeviceKeyEntry.key;

              // Set the new device key for this device
              final entry = DeviceKeys.fromMatrixDeviceKeys(
                rawDeviceKeyEntry.value,
                this,
                oldKeys[deviceId]?.lastActive,
              );
              final ed25519Key = entry.ed25519Key;
              final curve25519Key = entry.curve25519Key;
              if (entry.isValid &&
                  deviceId == entry.deviceId &&
                  ed25519Key != null &&
                  curve25519Key != null) {
                // Check if deviceId or deviceKeys are known
                if (!oldKeys.containsKey(deviceId)) {
                  final oldPublicKeys =
                      await database.deviceIdSeen(userId, deviceId);
                  if (oldPublicKeys != null &&
                      oldPublicKeys != curve25519Key + ed25519Key) {
                    Logs().w(
                      'Already seen Device ID has been added again. This might be an attack!',
                    );
                    continue;
                  }
                  final oldDeviceId = await database.publicKeySeen(ed25519Key);
                  if (oldDeviceId != null && oldDeviceId != deviceId) {
                    Logs().w(
                      'Already seen ED25519 has been added again. This might be an attack!',
                    );
                    continue;
                  }
                  final oldDeviceId2 =
                      await database.publicKeySeen(curve25519Key);
                  if (oldDeviceId2 != null && oldDeviceId2 != deviceId) {
                    Logs().w(
                      'Already seen Curve25519 has been added again. This might be an attack!',
                    );
                    continue;
                  }
                  await database.addSeenDeviceId(
                    userId,
                    deviceId,
                    curve25519Key + ed25519Key,
                  );
                  await database.addSeenPublicKey(ed25519Key, deviceId);
                  await database.addSeenPublicKey(curve25519Key, deviceId);
                }

                // is this a new key or the same one as an old one?
                // better store an update - the signatures might have changed!
                final oldKey = oldKeys[deviceId];
                if (oldKey == null ||
                    (oldKey.ed25519Key == entry.ed25519Key &&
                        oldKey.curve25519Key == entry.curve25519Key)) {
                  if (oldKey != null) {
                    // be sure to save the verified status
                    entry.setDirectVerified(oldKey.directVerified);
                    entry.blocked = oldKey.blocked;
                    entry.validSignatures = oldKey.validSignatures;
                  }
                  newKeys[deviceId] = entry; // ROOSTER
                  if (deviceId == deviceID &&
                      entry.ed25519Key == fingerprintKey) {
                    // Always trust the own device
                    entry.setDirectVerified(true);
                  }
                  dbActions.add(
                    () => database.storeUserDeviceKey(
                      userId,
                      deviceId,
                      json.encode(entry.toJson()),
                      entry.directVerified,
                      entry.blocked,
                      entry.lastActive.millisecondsSinceEpoch,
                    ),
                  );
                } else if (oldKeys.containsKey(deviceId)) {
                  // This shouldn't ever happen. The same device ID has gotten
                  // a new public key. So we ignore the update. TODO: ask krille
                  // if we should instead use the new key with unknown verified / blocked status
                  newKeys[deviceId] = oldKeys[deviceId]!; // ROOSTER
                }
              } else {
                Logs().w('Invalid device ${entry.userId}:${entry.deviceId}');
              }
            }
            // delete old/unused entries
            for (final oldDeviceKeyEntry in oldKeys.entries) {
              final deviceId = oldDeviceKeyEntry.key;
              if (!newKeys.containsKey(deviceId)) {
                // ROOSTER
                // we need to remove an old key
                dbActions
                    .add(() => database.removeUserDeviceKey(userId, deviceId));
              }
            }
            userKeys.deviceKeys = newKeys; // ROOSTER
            userKeys.outdated = false;
            dbActions
                .add(() => database.storeUserDeviceKeysInfo(userId, false));
          }
        }
        // next we parse and persist the cross signing keys
        final crossSigningTypes = {
          'master': response.masterKeys,
          'self_signing': response.selfSigningKeys,
          'user_signing': response.userSigningKeys,
        };
        for (final crossSigningKeysEntry in crossSigningTypes.entries) {
          final keyType = crossSigningKeysEntry.key;
          final keys = crossSigningKeysEntry.value;
          if (keys == null) {
            continue;
          }
          for (final crossSigningKeyListEntry in keys.entries) {
            final userId = crossSigningKeyListEntry.key;
            final userKeys =
                _userDeviceKeys[userId] ??= DeviceKeysList(userId, this);
            final oldKeys =
                Map<String, CrossSigningKey>.from(userKeys.crossSigningKeys);
            userKeys.crossSigningKeys = {};
            // add the types we aren't handling atm back
            for (final oldEntry in oldKeys.entries) {
              if (!oldEntry.value.usage.contains(keyType)) {
                userKeys.crossSigningKeys[oldEntry.key] = oldEntry.value;
              } else {
                // There is a previous cross-signing key with  this usage, that we no
                // longer need/use. Clear it from the database.
                dbActions.add(
                  () =>
                      database.removeUserCrossSigningKey(userId, oldEntry.key),
                );
              }
            }
            final entry = CrossSigningKey.fromMatrixCrossSigningKey(
              crossSigningKeyListEntry.value,
              this,
            );
            final publicKey = entry.publicKey;
            if (entry.isValid && publicKey != null) {
              final oldKey = oldKeys[publicKey];
              if (oldKey == null || oldKey.ed25519Key == entry.ed25519Key) {
                if (oldKey != null) {
                  // be sure to save the verification status
                  entry.setDirectVerified(oldKey.directVerified);
                  entry.blocked = oldKey.blocked;
                  entry.validSignatures = oldKey.validSignatures;
                }
                userKeys.crossSigningKeys[publicKey] = entry;
              } else {
                // This shouldn't ever happen. The same device ID has gotten
                // a new public key. So we ignore the update. TODO: ask krille
                // if we should instead use the new key with unknown verified / blocked status
                userKeys.crossSigningKeys[publicKey] = oldKey;
              }
              dbActions.add(
                () => database.storeUserCrossSigningKey(
                  userId,
                  publicKey,
                  json.encode(entry.toJson()),
                  entry.directVerified,
                  entry.blocked,
                ),
              );
            }
            _userDeviceKeys[userId]?.outdated = false;
            dbActions
                .add(() => database.storeUserDeviceKeysInfo(userId, false));
          }
        }

        // now process all the failures
        if (response.failures != null) {
          for (final failureDomain in response.failures?.keys ?? <String>[]) {
            _keyQueryFailures[failureDomain] = DateTime.now();
          }
        }
      }

      if (dbActions.isNotEmpty) {
        if (!isLogged()) return;
        await database.transaction(() async {
          for (final f in dbActions) {
            await f();
          }
        });
      }
    } catch (e, s) {
      Logs().e('[Vodozemac] Unable to update user device keys', e, s);
    }
  }

  bool _toDeviceQueueNeedsProcessing = true;

  /// Processes the to_device queue and tries to send every entry.
  /// This function MAY throw an error, which just means the to_device queue wasn't
  /// proccessed all the way.
  Future<void> processToDeviceQueue() async {
    final database = this.database;
    if (!_toDeviceQueueNeedsProcessing) {
      return;
    }
    final entries = await database.getToDeviceEventQueue();
    if (entries.isEmpty) {
      _toDeviceQueueNeedsProcessing = false;
      return;
    }
    for (final entry in entries) {
      // Convert the Json Map to the correct format regarding
      // https: //matrix.org/docs/spec/client_server/r0.6.1#put-matrix-client-r0-sendtodevice-eventtype-txnid
      final data = entry.content.map(
        (k, v) => MapEntry<String, Map<String, Map<String, dynamic>>>(
          k,
          (v as Map).map(
            (k, v) => MapEntry<String, Map<String, dynamic>>(
              k,
              Map<String, dynamic>.from(v),
            ),
          ),
        ),
      );

      try {
        await super.sendToDevice(entry.type, entry.txnId, data);
      } on MatrixException catch (e) {
        Logs().w(
          '[To-Device] failed to to_device message from the queue to the server. Ignoring error: $e',
        );
        Logs().w('Payload: $data');
      }
      await database.deleteFromToDeviceQueue(entry.id);
    }
  }

  /// Sends a raw to_device event with a [eventType], a [txnId] and a content
  /// [messages]. Before sending, it tries to re-send potentially queued
  /// to_device events and adds the current one to the queue, should it fail.
  @override
  Future<void> sendToDevice(
    String eventType,
    String txnId,
    Map<String, Map<String, Map<String, dynamic>>> messages,
  ) async {
    try {
      await processToDeviceQueue();
      await super.sendToDevice(eventType, txnId, messages);
    } catch (e, s) {
      Logs().w(
        '[Client] Problem while sending to_device event, retrying later...',
        e,
        s,
      );
      final database = this.database;
      _toDeviceQueueNeedsProcessing = true;
      await database.insertIntoToDeviceQueue(
        eventType,
        txnId,
        json.encode(messages),
      );
      rethrow;
    }
  }

  /// Send an (unencrypted) to device [message] of a specific [eventType] to all
  /// devices of a set of [users].
  Future<void> sendToDevicesOfUserIds(
    Set<String> users,
    String eventType,
    Map<String, dynamic> message, {
    String? messageId,
  }) async {
    // Send with send-to-device messaging
    final data = <String, Map<String, Map<String, dynamic>>>{};
    for (final user in users) {
      data[user] = {'*': message};
    }
    await sendToDevice(
      eventType,
      messageId ?? generateUniqueTransactionId(),
      data,
    );
    return;
  }

  final MultiLock<DeviceKeys> _sendToDeviceEncryptedLock = MultiLock();

  /// Sends an encrypted [message] of this [eventType] to these [deviceKeys].
  Future<void> sendToDeviceEncrypted(
    List<DeviceKeys> deviceKeys,
    String eventType,
    Map<String, dynamic> message, {
    String? messageId,
    bool onlyVerified = false,
  }) async {
    final encryption = this.encryption;
    if (!encryptionEnabled || encryption == null) return;
    // Don't send this message to blocked devices, and if specified onlyVerified
    // then only send it to verified devices
    if (deviceKeys.isNotEmpty) {
      deviceKeys.removeWhere(
        (DeviceKeys deviceKeys) =>
            deviceKeys.blocked ||
            (deviceKeys.userId == userID && deviceKeys.deviceId == deviceID) ||
            (onlyVerified && !deviceKeys.verified),
      );
      if (deviceKeys.isEmpty) return;
    }

    // So that we can guarantee order of encrypted to_device messages to be preserved we
    // must ensure that we don't attempt to encrypt multiple concurrent to_device messages
    // to the same device at the same time.
    // A failure to do so can result in edge-cases where encryption and sending order of
    // said to_device messages does not match up, resulting in an olm session corruption.
    // As we send to multiple devices at the same time, we may only proceed here if the lock for
    // *all* of them is freed and lock *all* of them while sending.

    try {
      await _sendToDeviceEncryptedLock.lock(deviceKeys);

      // Send with send-to-device messaging
      final data = await encryption.encryptToDeviceMessage(
        deviceKeys,
        eventType,
        message,
      );
      eventType = EventTypes.Encrypted;
      await sendToDevice(
        eventType,
        messageId ?? generateUniqueTransactionId(),
        data,
      );
    } finally {
      _sendToDeviceEncryptedLock.unlock(deviceKeys);
    }
  }

  /// Sends an encrypted [message] of this [eventType] to these [deviceKeys].
  /// This request happens partly in the background and partly in the
  /// foreground. It automatically chunks sending to device keys based on
  /// activity.
  Future<void> sendToDeviceEncryptedChunked(
    List<DeviceKeys> deviceKeys,
    String eventType,
    Map<String, dynamic> message,
  ) async {
    if (!encryptionEnabled) return;
    // be sure to copy our device keys list
    deviceKeys = List<DeviceKeys>.from(deviceKeys);
    deviceKeys.removeWhere(
      (DeviceKeys k) =>
          k.blocked || (k.userId == userID && k.deviceId == deviceID),
    );
    if (deviceKeys.isEmpty) return;
    message = message.copy(); // make sure we deep-copy the message
    // make sure all the olm sessions are loaded from database
    Logs().v('Sending to device chunked... (${deviceKeys.length} devices)');
    // sort so that devices we last received messages from get our message first
    deviceKeys.sort((keyA, keyB) => keyB.lastActive.compareTo(keyA.lastActive));
    // and now send out in chunks of 20
    const chunkSize = 20;

    // first we send out all the chunks that we await
    var i = 0;
    // we leave this in a for-loop for now, so that we can easily adjust the break condition
    // based on other things, if we want to hard-`await` more devices in the future
    for (; i < deviceKeys.length && i <= 0; i += chunkSize) {
      Logs().v('Sending chunk $i...');
      final chunk = deviceKeys.sublist(
        i,
        i + chunkSize > deviceKeys.length ? deviceKeys.length : i + chunkSize,
      );
      // and send
      await sendToDeviceEncrypted(chunk, eventType, message);
    }
    // now send out the background chunks
    if (i < deviceKeys.length) {
      // ignore: unawaited_futures
      () async {
        for (; i < deviceKeys.length; i += chunkSize) {
          // wait 50ms to not freeze the UI
          await Future.delayed(Duration(milliseconds: 50));
          Logs().v('Sending chunk $i...');
          final chunk = deviceKeys.sublist(
            i,
            i + chunkSize > deviceKeys.length
                ? deviceKeys.length
                : i + chunkSize,
          );
          // and send
          await sendToDeviceEncrypted(chunk, eventType, message);
        }
      }();
    }
  }

  /// Whether all push notifications are muted using the [.m.rule.master]
  /// rule of the push rules: https://matrix.org/docs/spec/client_server/r0.6.0#m-rule-master
  bool get allPushNotificationsMuted {
    final Map<String, Object?>? globalPushRules =
        _accountData[EventTypes.PushRules]
            ?.content
            .tryGetMap<String, Object?>('global');
    if (globalPushRules == null) return false;

    final globalPushRulesOverride = globalPushRules.tryGetList('override');
    if (globalPushRulesOverride != null) {
      for (final pushRule in globalPushRulesOverride) {
        if (pushRule['rule_id'] == '.m.rule.master') {
          return pushRule['enabled'];
        }
      }
    }
    return false;
  }

  Future<void> setMuteAllPushNotifications(bool muted) async {
    await setPushRuleEnabled(
      PushRuleKind.override,
      '.m.rule.master',
      muted,
    );
    return;
  }

  /// preference is always given to via over serverName, irrespective of what field
  /// you are trying to use
  @override
  Future<String> joinRoom(
    String roomIdOrAlias, {
    List<String>? serverName,
    List<String>? via,
    String? reason,
    ThirdPartySigned? thirdPartySigned,
  }) =>
      super.joinRoom(
        roomIdOrAlias,
        via: via ?? serverName,
        reason: reason,
        thirdPartySigned: thirdPartySigned,
      );

  /// Changes the password. You should either set oldPasswort or another authentication flow.
  @override
  Future<void> changePassword(
    String newPassword, {
    String? oldPassword,
    AuthenticationData? auth,
    bool? logoutDevices,
  }) async {
    final userID = this.userID;
    try {
      if (oldPassword != null && userID != null) {
        auth = AuthenticationPassword(
          identifier: AuthenticationUserIdentifier(user: userID),
          password: oldPassword,
        );
      }
      await super.changePassword(
        newPassword,
        auth: auth,
        logoutDevices: logoutDevices,
      );
    } on MatrixException catch (matrixException) {
      if (!matrixException.requireAdditionalAuthentication) {
        rethrow;
      }
      if (matrixException.authenticationFlows?.length != 1 ||
          !(matrixException.authenticationFlows?.first.stages
                  .contains(AuthenticationTypes.password) ??
              false)) {
        rethrow;
      }
      if (oldPassword == null || userID == null) {
        rethrow;
      }
      return changePassword(
        newPassword,
        auth: AuthenticationPassword(
          identifier: AuthenticationUserIdentifier(user: userID),
          password: oldPassword,
          session: matrixException.session,
        ),
        logoutDevices: logoutDevices,
      );
    } catch (_) {
      rethrow;
    }
  }

  /// Clear all local cached messages, room information and outbound group
  /// sessions and perform a new clean sync.
  Future<void> clearCache() async {
    await abortSync();
    _prevBatch = null;
    // ROOSTER: A clean sync on either transport, keeping the to-device
    // position, which is not cache.
    final continuity = _syncContinuity;
    if (continuity != null) {
      continuity
        ..legacySince = null
        ..pos = null;
      _slidingSync?.resetConnection();
    }
    _trackedUserIds = null;
    rooms.clear();
    _roomsById.clear(); // ROOSTER
    _clearMemoryCaches(); // ROOSTER
    await database.clearCache();
    if (continuity != null) {
      // ROOSTER
      await database.cacheCustomObject(
        SyncTransportContinuity.cacheKey,
        continuity.toJson(),
      );
    }
    encryption?.keyManager.clearOutboundGroupSessions();
    _eventsPendingDecryption.clear();
    onCacheCleared.add(true);
    // Restart the syncloop
    backgroundSync = true;
  }

  /// A list of mxids of users who are ignored.
  List<String> get ignoredUsers => List<String>.from(
        _accountData['m.ignored_user_list']
                ?.content
                .tryGetMap<String, Object?>('ignored_users')
                ?.keys ??
            <String>[],
      );

  /// Ignore another user. This will clear the local cached messages to
  /// hide all previous messages from this user.
  Future<void> ignoreUser(
    String userId, {
    /// Whether to also decline all invites and leave DM rooms with this user.
    bool leaveRooms = true,
  }) async {
    if (!userId.isValidMatrixId) {
      throw Exception('$userId is not a valid mxid!');
    }

    if (leaveRooms) {
      for (final room in rooms) {
        final isInviteFromUser = room.membership == Membership.invite &&
            room.getState(EventTypes.RoomMember, userID!)?.senderId == userId;

        if (room.directChatMatrixID == userId || isInviteFromUser) {
          try {
            await room.leave();
          } catch (e, s) {
            Logs().w('Unable to leave room with blocked user $userId', e, s);
          }
        }
      }
    }

    await setAccountData(userID!, 'm.ignored_user_list', {
      'ignored_users': Map.fromEntries(
        (ignoredUsers..add(userId)).map((key) => MapEntry(key, {})),
      ),
    });
    await clearCache();
    return;
  }

  /// Unignore a user. This will clear the local cached messages and request
  /// them again from the server to avoid gaps in the timeline.
  Future<void> unignoreUser(String userId) async {
    if (!userId.isValidMatrixId) {
      throw Exception('$userId is not a valid mxid!');
    }
    if (!ignoredUsers.contains(userId)) {
      throw Exception('$userId is not in the ignore list!');
    }
    await setAccountData(userID!, 'm.ignored_user_list', {
      'ignored_users': Map.fromEntries(
        (ignoredUsers..remove(userId)).map((key) => MapEntry(key, {})),
      ),
    });
    await clearCache();
    return;
  }

  /// The newest presence of this user if there is any. Fetches it from the
  /// database first and then from the server if necessary or returns offline.
  Future<CachedPresence> fetchCurrentPresence(
    String userId, {
    bool fetchOnlyFromCached = false,
  }) async {
    // ignore: deprecated_member_use_from_same_package
    final cachedPresence = presences[userId];
    if (cachedPresence != null) {
      return cachedPresence;
    }

    // ROOSTER: a presence stored since is in [presences], found above.
    if (fetchOnlyFromCached && _presenceNotStored.contains(userId)) {
      return CachedPresence.neverSeen(userId);
    }

    final dbPresence = await database.getPresence(userId);
    // ignore: deprecated_member_use_from_same_package
    if (dbPresence != null) return presences[userId] = dbPresence;

    // ROOSTER: remember that the database has none, so servers without
    // presence do not hit it on every typing notice, read receipt, and
    // message. Not in [presences]: that is the answer for everyone, and
    // nobody would ask the homeserver about this user again.
    if (fetchOnlyFromCached) {
      _presenceNotStored.add(userId);
      return CachedPresence.neverSeen(userId);
    }

    try {
      final result = await getPresence(userId);
      final presence = CachedPresence.fromPresenceResponse(result, userId);
      await database.storePresence(userId, presence);
      // ignore: deprecated_member_use_from_same_package
      return presences[userId] = presence;
    } catch (e) {
      final presence = CachedPresence.neverSeen(userId);
      await database.storePresence(userId, presence);
      // ignore: deprecated_member_use_from_same_package
      return presences[userId] = presence;
    }
  }

  bool _disposed = false;
  bool _aborted = false;
  Future _currentTransaction = Future.sync(() => {});

  /// Blackholes any ongoing sync call. Currently ongoing sync *processing* is
  /// still going to be finished, new data is ignored.
  Future<void> abortSync() async {
    _aborted = true;
    backgroundSync = false;
    _currentSyncId = -1;
    try {
      await _currentTransaction;
    } catch (_) {
      // No-OP
    }
    _currentSync = null;
    // reset _aborted for being able to restart the sync.
    _aborted = false;
  }

  /// Stops the synchronization and closes the database. After this
  /// you can safely make this Client instance null.
  Future<void> dispose({bool closeDatabase = true}) async {
    _disposed = true;
    _clearMemoryCaches(); // ROOSTER
    await abortSync();
    await encryption?.dispose();
    _encryption = null;
    try {
      if (closeDatabase) {
        await database
            .close()
            .catchError((e, s) => Logs().w('Failed to close database: ', e, s));
      }
    } catch (error, stacktrace) {
      Logs().w('Failed to close database: ', error, stacktrace);
    }
    return;
  }

  Future<void> _migrateFromLegacyDatabase({
    void Function(InitState)? onInitStateChanged,
    void Function()? onMigration,
  }) async {
    Logs().i('Check legacy database for migration data...');
    final legacyDatabase = await legacyDatabaseBuilder?.call(this);
    final migrateClient = await legacyDatabase?.getClient(clientName);
    final database = this.database;

    if (migrateClient == null || legacyDatabase == null) {
      await legacyDatabase?.close();
      _initLock = false;
      return;
    }
    Logs().i('Found data in the legacy database!');
    onInitStateChanged?.call(InitState.migratingDatabase);
    onMigration?.call();
    _id = migrateClient['client_id'];
    final tokenExpiresAtMs =
        int.tryParse(migrateClient.tryGet<String>('token_expires_at') ?? '');
    await database.insertClient(
      clientName,
      migrateClient['homeserver_url'],
      migrateClient['token'],
      tokenExpiresAtMs == null
          ? null
          : DateTime.fromMillisecondsSinceEpoch(tokenExpiresAtMs),
      migrateClient['refresh_token'],
      migrateClient['user_id'],
      migrateClient['device_id'],
      migrateClient['device_name'],
      null,
      migrateClient['olm_account'],
      migrateClient['oidc_client_id'],
    );
    Logs().d('Migrate SSSSCache...');
    for (final type in cacheTypes) {
      final ssssCache = await legacyDatabase.getSSSSCache(type);
      if (ssssCache != null) {
        Logs().d('Migrate $type...');
        await database.storeSSSSCache(
          type,
          ssssCache.keyId ?? '',
          ssssCache.ciphertext ?? '',
          ssssCache.content ?? '',
        );
      }
    }
    Logs().d('Migrate OLM sessions...');
    try {
      final olmSessions = await legacyDatabase.getAllOlmSessions();
      for (final identityKey in olmSessions.keys) {
        final sessions = olmSessions[identityKey]!;
        for (final sessionId in sessions.keys) {
          final session = sessions[sessionId]!;
          await database.storeOlmSession(
            identityKey,
            session['session_id'] as String,
            session['pickle'] as String,
            session['last_received'] as int,
          );
        }
      }
    } catch (e, s) {
      Logs().e('Unable to migrate OLM sessions!', e, s);
    }
    Logs().d('Migrate Device Keys...');
    final userDeviceKeys = await legacyDatabase.getUserDeviceKeys(this);
    for (final userId in userDeviceKeys.keys) {
      Logs().d('Migrate Device Keys of user $userId...');
      final deviceKeysList = userDeviceKeys[userId];
      for (final crossSigningKey
          in deviceKeysList?.crossSigningKeys.values ?? <CrossSigningKey>[]) {
        final pubKey = crossSigningKey.publicKey;
        if (pubKey != null) {
          Logs().d(
            'Migrate cross signing key with usage ${crossSigningKey.usage} and verified ${crossSigningKey.directVerified}...',
          );
          await database.storeUserCrossSigningKey(
            userId,
            pubKey,
            jsonEncode(crossSigningKey.toJson()),
            crossSigningKey.directVerified,
            crossSigningKey.blocked,
          );
        }
      }

      if (deviceKeysList != null) {
        for (final deviceKeys in deviceKeysList.deviceKeys.values) {
          final deviceId = deviceKeys.deviceId;
          if (deviceId != null) {
            Logs().d('Migrate device keys for ${deviceKeys.deviceId}...');
            await database.storeUserDeviceKey(
              userId,
              deviceId,
              jsonEncode(deviceKeys.toJson()),
              deviceKeys.directVerified,
              deviceKeys.blocked,
              deviceKeys.lastActive.millisecondsSinceEpoch,
            );
          }
        }
        Logs().d('Migrate user device keys info...');
        await database.storeUserDeviceKeysInfo(userId, deviceKeysList.outdated);
      }
    }
    Logs().d('Migrate inbound group sessions...');
    try {
      final sessions = await legacyDatabase.getAllInboundGroupSessions();
      for (var i = 0; i < sessions.length; i++) {
        Logs().d('$i / ${sessions.length}');
        final session = sessions[i];
        await database.storeInboundGroupSession(
          session.roomId,
          session.sessionId,
          session.pickle,
          session.content,
          session.indexes,
          session.allowedAtIndex,
          session.senderKey,
          session.senderClaimedKeys,
        );
      }
    } catch (e, s) {
      Logs().e('Unable to migrate inbound group sessions!', e, s);
    }

    await legacyDatabase.clear();
    await legacyDatabase.delete();

    _initLock = false;
    return init(
      waitForFirstSync: false,
      waitUntilLoadCompletedLoaded: false,
      onInitStateChanged: onInitStateChanged,
    );
  }

  /// Strips all information out of an event which isn't critical to the
  /// integrity of the server-side representation of the room.
  ///
  /// This cannot be undone.
  ///
  /// Any user with a power level greater than or equal to the `m.room.redaction`
  /// event power level may send redaction events in the room. If the user's power
  /// level is also greater than or equal to the `redact` power level of the room,
  /// the user may redact events sent by other users.
  ///
  /// Server administrators may redact events sent by users on their server.
  ///
  /// [roomId] The room from which to redact the event.
  ///
  /// [eventId] The ID of the event to redact
  ///
  /// [txnId] The [transaction ID](https://spec.matrix.org/unstable/client-server-api/#transaction-identifiers) for this event. Clients should generate a
  /// unique ID; it will be used by the server to ensure idempotency of requests.
  ///
  /// [reason] The reason for the event being redacted.
  ///
  /// [metadata] is a map which will be expanded and sent along the reason field
  ///
  /// returns `event_id`:
  /// A unique identifier for the event.
  Future<String?> redactEventWithMetadata(
    String roomId,
    String eventId,
    String txnId, {
    String? reason,
    Map<String, Object?>? metadata,
  }) async {
    final requestUri = Uri(
      path:
          '_matrix/client/v3/rooms/${Uri.encodeComponent(roomId)}/redact/${Uri.encodeComponent(eventId)}/${Uri.encodeComponent(txnId)}',
    );
    final request = http.Request('PUT', baseUri!.resolveUri(requestUri));
    request.headers['authorization'] = 'Bearer ${bearerToken!}';
    request.headers['content-type'] = 'application/json';
    request.bodyBytes = utf8.encode(
      jsonEncode({
        if (reason != null) 'reason': reason,
        if (metadata != null) ...metadata,
      }),
    );
    final response = await httpClient.send(request);
    final responseBody = await response.stream.toBytes();
    if (response.statusCode != 200) unexpectedResponse(response, responseBody);
    final responseString = utf8.decode(responseBody);
    final json = jsonDecode(responseString);
    return ((v) => v != null ? v as String : null)(json['event_id']);
  }
}

class SdkError {
  dynamic exception;
  StackTrace? stackTrace;

  SdkError({this.exception, this.stackTrace});
}

class SyncConnectionException implements Exception {
  final Object originalException;

  SyncConnectionException(this.originalException);
}

class SyncStatusUpdate {
  final SyncStatus status;
  final SdkError? error;
  final double? progress;

  const SyncStatusUpdate(this.status, {this.error, this.progress});
}

enum SyncStatus {
  waitingForResponse,
  processing,
  cleaningUp,
  finished,
  error,
}

class BadServerLoginTypesException implements Exception {
  final Set<String> serverLoginTypes, supportedLoginTypes;

  BadServerLoginTypesException(this.serverLoginTypes, this.supportedLoginTypes);

  @override
  String toString() =>
      'Server supports the Login Types: ${serverLoginTypes.toString()} but this application is only compatible with ${supportedLoginTypes.toString()}.';
}

// ROOSTER: Why following `/.well-known/matrix/client` redirects failed (MSC4402).
enum WellKnownRedirectFailure {
  /// The same URL came back: the redirects go round in a circle.
  loop,

  /// More than [Client.maxWellKnownRedirects] redirects.
  tooManyRedirects,

  /// A redirect to something other than http(s), such as `file:` or
  /// `javascript:`.
  unsupportedScheme,

  /// A redirect without a `Location` header.
  missingLocation,

  /// A `Location` header that is not a URL.
  invalidLocation,
}

// ROOSTER: Explicit error for a broken `/.well-known/matrix/client` redirect.
class WellKnownRedirectException implements Exception {
  final WellKnownRedirectFailure failure;

  /// The URL that answered with the redirect.
  final Uri from;

  /// Where it pointed, when it could be read.
  final Uri? target;

  WellKnownRedirectException(this.failure, this.from, {this.target});

  @override
  String toString() =>
      'WellKnownRedirectException: ${failure.name} at $from${target == null ? '' : ' -> ${target!.scheme}:'}';
}

// ROOSTER: Why the server discovery was refused for leaving HTTPS.
enum InsecureDiscoveryFailure {
  /// A `/.well-known/matrix/client` or `auth_metadata` redirect from
  /// https: to http:.
  redirect,

  /// A well-known fetched over HTTPS whose `m.homeserver.base_url` is
  /// http: on another machine.
  baseUrl,
}

// ROOSTER: The discovery would go from HTTPS to plain HTTP; nothing was
// asked of the http: URL.
class InsecureDiscoveryException implements Exception {
  final InsecureDiscoveryFailure failure;

  /// The https: URL the discovery was at (for [InsecureDiscoveryFailure.baseUrl],
  /// the server as it was given).
  final Uri from;

  /// The http: URL it pointed to.
  final Uri target;

  InsecureDiscoveryException(this.failure, this.from, this.target);

  @override
  String toString() =>
      'InsecureDiscoveryException: ${failure.name} from ${from.host} to http:${target.host}';
}

// ROOSTER: Explicit exception when a homeserver advertises no compatible Matrix spec version.
class BadServerVersionsException implements Exception {
  final Set<String> serverVersions, supportedVersions;

  BadServerVersionsException(this.serverVersions, this.supportedVersions);

  @override
  String toString() =>
      'Server supports the versions: ${serverVersions.toString()} but this application is only compatible with ${supportedVersions.toString()}.';
}

class FileTooBigMatrixException extends MatrixException {
  int actualFileSize;
  int maxFileSize;

  static String _formatFileSize(int size) {
    if (size < 1000) return '$size B';
    final i = (log(size) / log(1000)).floor();
    final num = (size / pow(1000, i));
    final round = num.round();
    final numString = round < 10
        ? num.toStringAsFixed(2)
        : round < 100
            ? num.toStringAsFixed(1)
            : round.toString();
    return '$numString ${'kMGTPEZY'[i - 1]}B';
  }

  FileTooBigMatrixException(this.actualFileSize, this.maxFileSize)
      : super.fromJson({
          'errcode': MatrixError.M_TOO_LARGE,
          'error':
              'File size ${_formatFileSize(actualFileSize)} exceeds allowed maximum of ${_formatFileSize(maxFileSize)}',
        });

  @override
  String toString() =>
      'File size ${_formatFileSize(actualFileSize)} exceeds allowed maximum of ${_formatFileSize(maxFileSize)}';
}

class ArchivedRoom {
  final Room room;
  final Timeline timeline;

  ArchivedRoom({required this.room, required this.timeline});
}

/// ROOSTER: A state event of a timeline that came with `state_after` (Matrix
/// v1.16 MSC4222), as the database gets it: an event of the stored timeline
/// that is not room state.
///
/// [DatabaseApi.storeEventUpdate] stores a timeline event that has a state key
/// as room state too. Its signature cannot say otherwise: the database the app
/// uses outside the browser (`matrix_dart_sdk_drift_db`) implements
/// [DatabaseApi] in another package, and would no longer compile. So this
/// event has no [stateKey], which is what a database looks at before it
/// stores state, and writes the real one in [toJson], which is what a
/// database stores in the timeline.
class _TimelineOnlyEvent extends Event {
  final String _stateKey;

  _TimelineOnlyEvent(Event event, this._stateKey)
      : super(
          status: event.status,
          content: event.content,
          type: event.type,
          eventId: event.eventId,
          senderId: event.senderId,
          originServerTs: event.originServerTs,
          unsigned: event.unsigned,
          prevContent: event.prevContent,
          redacts: event.redacts,
          room: event.room,
          originalSource: event.originalSource,
        );

  @override
  Map<String, dynamic> toJson() => super.toJson()..['state_key'] = _stateKey;
}

/// An event that is waiting for a key to arrive to decrypt. Times out after some time.
class _EventPendingDecryption {
  DateTime addedAt = DateTime.now();

  Event event;

  bool get timedOut =>
      addedAt.add(Duration(minutes: 5)).isBefore(DateTime.now());

  _EventPendingDecryption(this.event);
}

enum InitState {
  /// Initialization has been started. Client fetches information from the database.
  initializing,

  /// The database has been updated. A migration is in progress.
  migratingDatabase,

  /// The encryption module will be set up now. For the first login this also
  /// includes uploading keys to the server.
  settingUpEncryption,

  /// The client is loading rooms, device keys and account data from the
  /// database.
  loadingData,

  /// The client waits now for the first sync before procceeding. Get more
  /// information from `Client.onSyncUpdate`.
  waitingForFirstSync,

  /// Initialization is complete without errors. The client is now either
  /// logged in or no active session was found.
  finished,

  /// Initialization has been completed with an error.
  error,
}

/// Sets the security level with which devices keys should be shared with
enum ShareKeysWith {
  /// Keys are shared with all devices if they are not explicitely blocked
  all,

  /// Once a user has enabled cross signing, keys are no longer shared with
  /// devices which are not cross verified by the cross signing keys of this
  /// user. This does not require that the user needs to be verified.
  crossVerifiedIfEnabled,

  /// Keys are only shared with cross verified devices. If a user has not
  /// enabled cross signing, then all devices must be verified manually first.
  /// This does not require that the user needs to be verified.
  crossVerified,

  /// Keys are only shared with direct verified devices. So either the device
  /// or the user must be manually verified first, before keys are shared. By
  /// using cross signing, it is enough to verify the user and then the user
  /// can verify their devices.
  directlyVerifiedOnly,
}

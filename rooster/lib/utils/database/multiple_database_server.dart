import 'dart:io';
import 'dart:isolate';
import 'dart:ui';

import 'package:rooster/client/matrix/database/matrix_database_io.dart';
import 'package:rooster/debug/log.dart';
import 'package:drift/drift.dart';
import 'package:drift/isolate.dart';

final class MultiDatabaseServer {
  final Map<String, DriftIsolate> _activeIsolates = {};
  final ReceivePort _receiveConnections = ReceivePort();

  MultiDatabaseServer() {
    _receiveConnections.listen((message) {
      if (message is! List) {
        Log.e("Expected to receive a list");
        return;
      }

      if (message.length != 3) {
        Log.e("Received list of incorrect length");
        return;
      }

      final name = message[0];
      final port = message[1];
      final readOnly = message[2] as bool;

      if (name is! String) {
        Log.e("list[0] was not a string");
        return;
      }

      if (port is! SendPort) {
        Log.e("list[1] was not a SendPort");
        return;
      }

      try {
        final isolate = _activeIsolates.putIfAbsent(
          name,
          () {
            return DriftIsolate.inCurrent(
                // Auto-detect serialization per client: same isolate group uses
                // zero-copy transfer; cross-engine Android background isolates
                // negotiate serialization automatically.
                () => setupNativeDatabase(File(name), readOnly: readOnly));
          },
        );
        port.send(isolate.connectPort);
      } catch (e) {
        // Said to whoever asked. Uncaught, it ended this isolate, and every
        // account waited for its database for ever, the app never opening.
        port.send("Could not open the database: $e");
      }
    });
  }
}

/// A database that cannot be opened: no permission, not a database.
class DatabaseOpenException implements Exception {
  DatabaseOpenException(this.message);
  final String message;

  @override
  String toString() => message;
}

class DatabaseIsolate {
  static final receiveConnectPort = ReceivePort();
  static SendPort? connectToServer;
  static const isolateName = "com.pondlabs.rooster.database_isolate";

  static Future<void> start() async {
    connectToServer = IsolateNameServer.lookupPortByName(isolateName);
    if (connectToServer == null) {
      Isolate.spawn(
        (SendPort port) {
          final server = MultiDatabaseServer();
          port.send(server._receiveConnections.sendPort);
        },
        receiveConnectPort.sendPort,
        debugName: "Database Isolate",
      );

      connectToServer = await receiveConnectPort.first as SendPort;
      IsolateNameServer.registerPortWithName(connectToServer!, isolateName);
    }
  }

  static Future<DatabaseConnection> connect(String databaseName,
      {bool readOnly = false}) async {
    if (connectToServer == null) {
      await start();
    }

    final response = ReceivePort();

    connectToServer!.send([databaseName, response.sendPort, readOnly]);

    final answer = await response.first;
    if (answer is! SendPort) throw DatabaseOpenException("$answer");
    return DriftIsolate.fromConnectPort(answer).connect();
  }
}

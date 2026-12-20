import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// `dart:io`'s client, keeping an idle connection for [idle].
HttpClient keepAliveIoClient(Duration idle, {int? maxConnectionsPerHost}) {
  final client = HttpClient()..idleTimeout = idle;
  if (maxConnectionsPerHost != null) {
    client.maxConnectionsPerHost = maxConnectionsPerHost;
  }
  return client;
}

http.Client keepAliveHttpClient(Duration idle, {int? maxConnectionsPerHost}) =>
    IOClient(
        keepAliveIoClient(idle, maxConnectionsPerHost: maxConnectionsPerHost));

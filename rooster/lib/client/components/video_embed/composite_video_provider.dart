import 'package:http/http.dart' as http;
import 'package:rooster/utils/network/keep_alive_client.dart';

import 'providers/generic_video_provider.dart';
import 'providers/instagram_provider.dart';
import 'providers/twitter_provider.dart';
import 'providers/youtube_provider.dart';
import 'video_embed_info.dart';
import 'video_provider.dart';

/// Composite registry coordinating multiple video providers.
class CompositeVideoProvider {
  final List<VideoProvider> _providers;

  static final http.Client _sharedHttpClient =
      keepAliveHttpClient(const Duration(seconds: 60));

  CompositeVideoProvider({
    List<VideoProvider>? providers,
    http.Client? httpClient,
  }) : _providers = providers ??
            [
              YouTubeProvider(httpClient: httpClient),
              TwitterProvider(httpClient: httpClient),
              InstagramProvider(httpClient: httpClient),
              GenericVideoProvider(),
            ];

  static final CompositeVideoProvider instance =
      CompositeVideoProvider(httpClient: _sharedHttpClient);

  List<VideoProvider> get providers => List.unmodifiable(_providers);

  /// Registers a new provider, prepending it to prioritize specialized implementations.
  void registerProvider(VideoProvider provider) {
    _providers.insert(0, provider);
  }

  /// Takes back a provider given to [registerProvider].
  void unregisterProvider(VideoProvider provider) {
    _providers.remove(provider);
  }

  bool canHandle(Uri uri) {
    for (final provider in _providers) {
      if (provider.canHandle(uri)) return true;
    }
    return false;
  }

  VideoProvider? findProvider(Uri uri) {
    for (final provider in _providers) {
      if (provider.canHandle(uri)) return provider;
    }
    return null;
  }

  Future<VideoEmbedInfo?> resolve(
    Uri uri, {
    bool fetchPlayback = false,
    http.Client? client,
  }) async {
    final provider = findProvider(uri);
    if (provider == null) return null;
    return await provider.resolve(uri,
        fetchPlayback: fetchPlayback, client: client);
  }
}

import 'package:matrix/matrix.dart' hide Result;

extension RequestAndCache on Client {
  Future<T> requestAndCache<T>(
    Future<T> Function() requestFunc, {
    required T Function(Map<String, Object?> json) fromJson,
    required Map<String, Object?> Function(T) toJson,
    required String cacheKey,
    required Duration cacheLifetime,
    required bool throwOnUpdateFailure,
  }) async {
    if (cacheLifetime == Duration.zero || !isLogged()) return requestFunc();

    // ROOSTER: fast in-memory cache + in-flight deduplication before hitting
    // the database isolate or the network.
    final now = DateTime.now();
    final memHit = memoryRequestCache[cacheKey];
    if (memHit != null && memHit.expiresAt.isAfter(now) && memHit.value is T) {
      return memHit.value as T;
    }

    final inFlight = inFlightRequestCache[cacheKey];
    if (inFlight != null) {
      final result = await inFlight;
      if (result is T) return result;
    }

    final future = () async {
      final cachedResponse = await database.getCustomCacheObject(cacheKey);
      if (cachedResponse != null) {
        final expiresAt = cachedResponse.savedAt.add(cacheLifetime);
        if (expiresAt.isAfter(DateTime.now())) {
          final parsed = fromJson(cachedResponse.content);
          memoryRequestCache[cacheKey] = (value: parsed, expiresAt: expiresAt);
          return parsed;
        }
      }

      try {
        final content = await requestFunc();
        final savedAt = DateTime.now();
        await database.cacheCustomObject(cacheKey, toJson(content));
        memoryRequestCache[cacheKey] = (
          value: content,
          expiresAt: savedAt.add(cacheLifetime),
        );
        return content;
      } catch (error, stackTrace) {
        Logs().w(
          'Unable to update cache for $cacheKey',
          error,
          stackTrace,
        );

        if (!throwOnUpdateFailure && cachedResponse != null) {
          return fromJson(cachedResponse.content);
        }
        rethrow;
      }
    }();

    inFlightRequestCache[cacheKey] = future;
    try {
      return await future;
    } finally {
      if (identical(inFlightRequestCache[cacheKey], future)) {
        inFlightRequestCache.remove(cacheKey);
      }
    }
  }
}

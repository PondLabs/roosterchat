import 'dart:math';

import 'package:rooster/debug/log.dart';
import 'package:rooster/client/components/url_preview/url_preview_component.dart';
import 'package:rooster/client/components/video_embed/composite_video_provider.dart';
import 'package:rooster/client/components/video_embed/providers/generic_video_provider.dart';
import 'package:rooster/client/components/video_embed/providers/twitter_provider.dart';
import 'package:rooster/client/components/video_embed/video_embed_info.dart';
import 'package:rooster/client/components/video_embed/video_playback_source.dart';
import 'package:rooster/ui/atoms/lightbox.dart';
import 'package:rooster/ui/atoms/message_attachment.dart';
import 'package:rooster/ui/atoms/shimmer_loading.dart';
import 'package:rooster/ui/molecules/video_player/video_playback_dialog.dart';
import 'package:rooster/ui/molecules/x_post_text.dart';
import 'package:rooster/utils/links/link_utils.dart';
import 'package:rooster/client/components/video_embed/x_post.dart';
import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:intl/intl.dart' as intl;
import 'package:tiamat/atoms/avatar.dart';
import 'package:tiamat/atoms/tile.dart';

typedef VideoPreviewOpener = Future<void> Function(
  BuildContext context,
  VideoEmbedInfo video,
  bool autoplay,
);

class UrlPreviewWidget extends StatefulWidget {
  const UrlPreviewWidget(
    this.data, {
    super.key,
    this.onOpenLink,
    this.onOpenVideo,
    this.provider,
    this.supportsOfficialEmbeds,
    this.networkImage,
    this.onOpenXLink,
  });

  final UrlPreviewData? data;
  final void Function()? onOpenLink;
  final VideoPreviewOpener? onOpenVideo;
  final CompositeVideoProvider? provider;

  /// Overrides [VideoPlaybackDialog.supportsOfficialEmbeds], for tests.
  final bool? supportsOfficialEmbeds;

  /// Loads the X card's avatars, the cells of a grid that holds a video and
  /// the quoted post's media instead of [NetworkImage], for tests.
  final ImageProvider Function(Uri url)? networkImage;

  /// Opens what an X card links to besides the post it previews (a link,
  /// @mention or #hashtag in the text, the quoted post, a post whose "+N"
  /// hides a video) instead of [LinkUtils.open], for tests.
  final void Function(Uri link)? onOpenXLink;

  static String get messageMediaVideoUnavailable =>
      intl.Intl.message("Video unavailable. Please try again.",
          name: "messageMediaVideoUnavailable",
          desc: "Shown at the bottom of the window when a video from a link "
              "preview could not be opened");

  static String labelMediaGridHiddenCount(int howMany) =>
      intl.Intl.message("+$howMany",
          name: "labelMediaGridHiddenCount",
          args: [howMany],
          desc: "Over the last cell of a link preview's photo grid, which "
              "shows four photos at most: how many more the post has");

  static String promptMediaGridShowMorePhotos(int howMany) =>
      intl.Intl.plural(howMany,
          one: "Show 1 more photo",
          other: "Show $howMany more photos",
          name: "promptMediaGridShowMorePhotos",
          args: [howMany],
          desc: "Read by screen readers for the last cell of a link "
              "preview's photo grid, which opens the image viewer on the "
              "photos that did not fit in the grid");

  static String promptXQuoteOpenForMore(int howMany) =>
      intl.Intl.plural(howMany,
          one: "Open the post to see 1 more item",
          other: "Open the post to see $howMany more items",
          name: "promptXQuoteOpenForMore",
          args: [howMany],
          desc: "Read by screen readers for the last cell of an X post's "
              "media grid (the linked post's or the quoted post's) when "
              "what did not fit includes videos: it opens the post on X, "
              "where every photo and video is");

  static String get promptMediaGridPlayVideo => intl.Intl.message("Play video",
      name: "promptMediaGridPlayVideo",
      desc: "Read by screen readers for a video in the media grid of an X "
          "post's link preview, next to its photos or other videos: "
          "activating it plays that video");

  static String get promptMediaGridPlayGif => intl.Intl.message("Play GIF",
      name: "promptMediaGridPlayGif",
      desc: "Read by screen readers for an animated GIF in the media grid "
          "of an X post's link preview: activating it plays that GIF");

  @override
  State<UrlPreviewWidget> createState() => _UrlPreviewWidgetState();
}

class _UrlPreviewWidgetState extends State<UrlPreviewWidget> {
  double titleWidth = 0;
  double bodyWidth1 = 0;
  double bodyWidth2 = 0;

  bool isLoadingPlayback = false;

  static String? _cachedDateLocale;
  static intl.DateFormat? _cachedXDateFormat;
  static String? _cachedNumberLocale;
  static intl.NumberFormat? _cachedCompactFormat;

  static intl.DateFormat _xDateFormat() {
    final locale = intl.Intl.getCurrentLocale();
    if (_cachedDateLocale != locale || _cachedXDateFormat == null) {
      _cachedDateLocale = locale;
      _cachedXDateFormat = intl.DateFormat.yMMMd().add_jm();
    }
    return _cachedXDateFormat!;
  }

  static intl.NumberFormat _compactFormat() {
    final locale = intl.Intl.getCurrentLocale();
    if (_cachedNumberLocale != locale || _cachedCompactFormat == null) {
      _cachedNumberLocale = locale;
      _cachedCompactFormat = intl.NumberFormat.compact();
    }
    return _cachedCompactFormat!;
  }

  @override
  void initState() {
    final rng = Random();
    titleWidth = (rng.nextDouble() * 50) + 50;
    bodyWidth1 = (rng.nextDouble() * 200) + 100;
    bodyWidth2 = (rng.nextDouble() * 200) + 100;

    super.initState();
  }

  CompositeVideoProvider get provider =>
      widget.provider ?? CompositeVideoProvider.instance;

  bool get supportsOfficialEmbeds =>
      widget.supportsOfficialEmbeds ??
      VideoPlaybackDialog.supportsOfficialEmbeds;

  // Not provider.canHandle: providers claim links that may not hold a video
  // (X posts with only text or photos), so trust what the preview resolved.
  bool get isVideo =>
      widget.data?.type == UrlDestinationType.video ||
      widget.data?.videoEmbedInfo != null;

  bool get isShortForm => widget.data?.videoEmbedInfo?.isShortForm ?? false;

  // Photo posts get media-card scale (like videos), not the compact page card.
  bool get isPhotoPost =>
      widget.data?.images.isNotEmpty == true ||
      widget.data?.type == UrlDestinationType.image;

  bool get isGallery => (widget.data?.images.length ?? 0) > 1;

  // A link straight to an image has nothing to say besides the image, so it
  // shows the image alone, like an image attachment, with no card around it.
  bool get isBareImage =>
      !hasBody &&
      !isVideo &&
      !isGallery &&
      widget.data?.image != null &&
      widget.data?.video == null;

  // Discord-style link embeds put a page's og:image on the right as a small
  // thumbnail, and reserve full media below the text for videos and photos.
  bool get isPageThumbnail =>
      hasBody &&
      !isVideo &&
      !isPhotoPost &&
      widget.data?.image != null &&
      widget.data?.video == null;

  Future<void> _openVideo({required bool autoplay}) async {
    setState(() {
      isLoadingPlayback = true;
    });

    try {
      final uri = widget.data?.uri;
      if (uri != null) {
        final resolved = await _resolvePlayback(uri);
        // Nothing here can play it: either no provider knows the link (an
        // og:video that is an HTML player page), or there is no web view to
        // host the provider's player (issue #19). Hand it to the browser.
        if (resolved == null ||
            (resolved.playbackSource is OfficialVideoEmbedSource &&
                !supportsOfficialEmbeds)) {
          if (mounted) {
            setState(() => isLoadingPlayback = false);
            _openLink();
          }
          return;
        }
        if (mounted) {
          setState(() => isLoadingPlayback = false);
          final opener = widget.onOpenVideo ??
              (context, video, auto) => VideoPlaybackDialog.show(
                    context,
                    video: video,
                    autoplay: auto,
                  );
          await opener(context, resolved, autoplay);
          return;
        }
      }
    } catch (e, s) {
      Log.onError(e, s, content: "Could not play the video of a link");
    }

    if (mounted) {
      setState(() => isLoadingPlayback = false);
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(
          content: Text(UrlPreviewWidget.messageMediaVideoUnavailable),
        ),
      );
    }
  }

  Future<VideoEmbedInfo?> _resolvePlayback(Uri uri) async {
    final current = widget.data?.videoEmbedInfo;
    if (current?.playbackSource != null) return current;

    final streamUrl = widget.data?.video?.streamUrl;
    if (streamUrl != null) {
      return (current ??
              VideoEmbedInfo(
                originalUrl: uri,
                title:
                    widget.data?.title ?? GenericVideoProvider.labelMediaVideo,
                platformName: widget.data?.siteName ??
                    GenericVideoProvider.labelMediaVideo,
                aspectRatio: widget.data?.video?.aspectRatio,
              ))
          .copyWith(playbackSource: NativeVideoSource(streamUrl));
    }

    if (!provider.canHandle(uri)) return null;
    return await provider.resolve(uri, fetchPlayback: true);
  }

  void _openLink() {
    if (widget.onOpenLink != null) {
      widget.onOpenLink?.call();
    } else if (widget.data?.uri != null) {
      LinkUtils.open(widget.data!.uri, context: context);
    }
  }

  @override
  Widget build(BuildContext context) {
    final xPost = widget.data?.xPost;
    if (xPost != null) return _buildXCard(xPost);
    if (isBareImage) return _buildBareImage();

    final double maxWidth;
    final double maxHeight;
    if (isVideo) {
      maxWidth = isShortForm ? 280 : 480;
      maxHeight = isShortForm ? 480 : 420;
    } else if (isPhotoPost) {
      maxWidth = 480;
      // Room for the text body plus a media cap of 480; the photo shrinks
      // within what is left, so the card never overflows.
      maxHeight = 620;
    } else {
      maxWidth = 480;
      maxHeight = isPageThumbnail ? double.infinity : 420;
    }

    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Tile.surfaceContainer(
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: const ValueKey('url-preview-card'),
            onTap: widget.data == null || (isVideo && isLoadingPlayback)
                ? null
                : isVideo
                    ? () => _openVideo(autoplay: false)
                    : _openLink,
            child: Padding(
              padding: const EdgeInsets.all(12.0),
              child: Column(
                mainAxisAlignment: MainAxisAlignment.start,
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: maxWidth,
                        maxHeight: maxHeight,
                      ),
                      child: widget.data == null
                          ? buildLoadingDisplay()
                          : Column(
                              mainAxisSize: MainAxisSize.min,
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisAlignment: MainAxisAlignment.start,
                              children: [
                                if (isPageThumbnail)
                                  Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Expanded(child: body(context)),
                                      const SizedBox(width: 10),
                                      _buildPageThumbnail(),
                                    ],
                                  )
                                else ...[
                                  Align(
                                    alignment: Alignment.topLeft,
                                    child: body(context),
                                  ),
                                  if (hasBody)
                                    const SizedBox(
                                      width: 10,
                                      height: 10,
                                    ),
                                  if (isVideo)
                                    Flexible(child: _buildVideoThumbnail())
                                  else if (isGallery)
                                    Flexible(child: _buildPhotoGrid())
                                  else if (widget.data!.image != null &&
                                      widget.data?.video == null)
                                    Flexible(
                                      child: isPhotoPost
                                          ? ConstrainedBox(
                                              constraints: const BoxConstraints(
                                                  maxHeight: 480),
                                              child: image(),
                                            )
                                          : image(),
                                    )
                                  else if (widget.data!.video != null)
                                    MessageAttachment(
                                      previewMedia: true,
                                      widget.data!.video!,
                                      constrainSize: false,
                                    ),
                                ],
                              ],
                            ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildVideoThumbnail() {
    final aspect = widget.data?.videoEmbedInfo?.aspectRatio ??
        (isShortForm ? (9.0 / 16.0) : (16.0 / 9.0));
    final platformName =
        widget.data?.videoEmbedInfo?.platformName ?? widget.data?.siteName;
    // An X post's GIF has no length; it says what it is instead.
    final duration = widget.data?.videoEmbedInfo?.duration;
    final badge = widget.data?.xPost?.video?.type == XMediaType.gif
        ? _gifBadge
        : duration != null
            ? _formatDuration(duration)
            : null;

    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: Material(
        color: Colors.black26,
        child: Stack(
          alignment: Alignment.center,
          children: [
            if (widget.data?.image != null)
              AspectRatio(
                aspectRatio: aspect,
                child: Image(
                  image: widget.data!.image!,
                  filterQuality: FilterQuality.medium,
                  fit: BoxFit.cover,
                  frameBuilder: _fadeIn,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
              )
            else
              AspectRatio(
                aspectRatio: aspect,
                child: Container(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                ),
              ),
            Positioned.fill(
              child: Container(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.1),
                      Colors.black.withValues(alpha: 0.45),
                    ],
                  ),
                ),
              ),
            ),
            if (isLoadingPlayback)
              const SizedBox(
                width: 44,
                height: 44,
                child: CircularProgressIndicator(
                  strokeWidth: 3,
                  color: Colors.white,
                ),
              )
            else
              InkWell(
                key: const ValueKey('url-preview-play'),
                onTap: () => _openVideo(autoplay: true),
                customBorder: const CircleBorder(),
                child: Container(
                  width: 48,
                  height: 48,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.7),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.8),
                      width: 1.5,
                    ),
                  ),
                  child: const Icon(
                    Icons.play_arrow_rounded,
                    color: Colors.white,
                    size: 32,
                  ),
                ),
              ),
            if (platformName != null)
              Positioned(
                top: 8,
                left: 8,
                child: Container(
                  key: const ValueKey('url-preview-badge'),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.75),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (isShortForm)
                        const Padding(
                          padding: EdgeInsets.only(right: 3.0),
                          child: Icon(
                            Icons.bolt,
                            size: 13,
                            color: Colors.redAccent,
                          ),
                        ),
                      Text(
                        platformName,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 11,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (badge != null)
              Positioned(
                bottom: 8,
                right: 8,
                child: Container(
                  key: const ValueKey('url-preview-duration'),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.8),
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: Text(
                    badge,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  // Not translated: the format's name, written the same in every language.
  static const _gifBadge = 'GIF';

  String _formatDuration(Duration duration) {
    final minutes = duration.inMinutes;
    final seconds = duration.inSeconds % 60;
    if (duration.inHours > 0) {
      final hours = duration.inHours;
      final remMinutes = minutes % 60;
      return '$hours:${remMinutes.toString().padLeft(2, '0')}:${seconds.toString().padLeft(2, '0')}';
    }
    return '$minutes:${seconds.toString().padLeft(2, '0')}';
  }

  /// The card is shown as soon as its text is known, before its images have
  /// downloaded. Each image fades in over the space kept for it.
  static Widget _fadeIn(BuildContext context, Widget child, int? frame,
      bool wasSynchronouslyLoaded) {
    if (wasSynchronouslyLoaded) return child;
    return AnimatedOpacity(
      opacity: frame == null ? 0 : 1,
      duration: const Duration(milliseconds: 150),
      curve: Curves.easeOut,
      child: child,
    );
  }

  Widget buildLoadingDisplay() {
    final color = Theme.of(context).colorScheme.surfaceContainerLowest;
    return Shimmer(
      child: ShimmerLoading(
        isLoading: true,
        child: SizedBox(
          height: 300,
          child: Row(
            children: [
              Flexible(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.start,
                  children: [
                    Container(
                      height: 14,
                      width: titleWidth,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(4),
                        color: color,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Container(
                      height: 10,
                      width: bodyWidth1,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(4),
                        color: color,
                      ),
                    ),
                    const SizedBox(height: 5),
                    Container(
                      height: 10,
                      width: bodyWidth2,
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(4),
                        color: color,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(
                          maxHeight: 180,
                          maxWidth: 300,
                        ),
                        child: Container(color: color),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget image() {
    final photos = widget.data!.images;
    final picture = ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: InkWell(
        onTap: widget.data?.type != UrlDestinationType.video
            ? () {
                Lightbox.show(context,
                    image: photos.firstOrNull?.full ?? widget.data!.image);
              }
            : null,
        child: Image(
          image: widget.data!.image!,
          filterQuality: FilterQuality.medium,
          fit: BoxFit.cover,
          frameBuilder: _fadeIn,
          errorBuilder: (_, __, ___) => const SizedBox.shrink(),
        ),
      ),
    );

    // Post media knows its dimensions up front, so reserve the space instead
    // of letting the card jump when the photo loads.
    final aspectRatio = photos.isEmpty
        ? widget.data!.imageAspectRatio
        : photos.first.aspectRatio;
    if (aspectRatio == null || aspectRatio <= 0) return picture;
    return AspectRatio(aspectRatio: aspectRatio, child: picture);
  }

  /// Media-card scale, like photo posts. Small images keep their own size.
  Widget _buildBareImage() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          key: const ValueKey('url-preview-image'),
          onTap: () => Lightbox.show(context, image: widget.data!.image),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480, maxHeight: 480),
            child: Image(
              image: widget.data!.image!,
              filterQuality: FilterQuality.medium,
              fit: BoxFit.contain,
              frameBuilder: (context, child, frame, wasSynchronouslyLoaded) {
                if (frame != null || wasSynchronouslyLoaded) return child;
                // The card is shown before the image has downloaded, and an
                // image has no size until it has. Hold a box of its shape
                // (16:9 when the link doesn't say) meanwhile.
                return AspectRatio(
                  key: const ValueKey('url-preview-image-loading'),
                  aspectRatio: widget.data!.imageAspectRatio ?? 16 / 9,
                  child: ColoredBox(
                    color:
                        Theme.of(context).colorScheme.surfaceContainerHighest,
                  ),
                );
              },
              // The link led somewhere that isn't an image after all (a 403
              // page, a dead link): show nothing rather than a broken image.
              errorBuilder: (_, __, ___) => const SizedBox.shrink(),
            ),
          ),
        ),
      ),
    );
  }

  /// A page's og:image, right-aligned and small, the way Discord frames
  /// link embeds with a thumbnail instead of a hero image.
  Widget _buildPageThumbnail() {
    return ClipRRect(
      borderRadius: BorderRadius.circular(6),
      child: InkWell(
        onTap: () => Lightbox.show(context, image: widget.data!.image),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 120, maxHeight: 120),
          child: Image(
            image: widget.data!.image!,
            filterQuality: FilterQuality.medium,
            fit: BoxFit.cover,
            frameBuilder: _fadeIn,
            errorBuilder: (_, __, ___) => const SizedBox.shrink(),
          ),
        ),
      ),
    );
  }

  static const double _photoGridGap = 4;

  /// A post's photos in [_mediaGrid]. Each opens in the lightbox on tap,
  /// like multi-image room messages. A post with more than four (X allows
  /// 20, an Instagram carousel has up to 20) shows its first four, the
  /// fourth dimmed under "+N"; the lightbox pages through every photo.
  Widget _buildPhotoGrid() {
    final all = widget.data!.images;
    final shown = min(all.length, 4);
    final hidden = all.length - shown;
    // Only the last cell carries the count of what did not fit.
    return _mediaGrid(
      shown,
      (index, size) =>
          _photoCell(all, index, size, hidden: index == shown - 1 ? hidden : 0),
    );
  }

  /// X's layout for [count] cells, two to four: 2 side by side, 3 as one
  /// large cell next to two stacked ones, 4 as a 2x2. Cells are squares;
  /// [cell] builds cell [index], [size] wide and tall.
  Widget _mediaGrid(int count, Widget Function(int index, double size) cell) {
    return LayoutBuilder(builder: (context, constraints) {
      const gap = _photoGridGap;

      if (count == 3) {
        final large =
            min((constraints.maxWidth - gap) * 2 / 3, constraints.maxHeight);
        final small = (large - gap) / 2;
        if (small <= 0) return const SizedBox.shrink();
        return Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            cell(0, large),
            const SizedBox(width: gap),
            Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                cell(1, small),
                const SizedBox(height: gap),
                cell(2, small),
              ],
            ),
          ],
        );
      }

      final rows = count <= 2 ? 1 : 2;
      final side = min(
          (constraints.maxWidth - gap) / 2,
          rows == 1
              ? constraints.maxHeight
              : (constraints.maxHeight - gap) / 2);
      if (side <= 0) return const SizedBox.shrink();

      return Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (var row = 0; row < (count + 1) ~/ 2; row++) ...[
            if (row > 0) const SizedBox(height: gap),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                cell(row * 2, side),
                if (row * 2 + 1 < count) ...[
                  const SizedBox(width: gap),
                  cell(row * 2 + 1, side),
                ],
              ],
            ),
          ],
        ],
      );
    });
  }

  /// Cell [index] of the grid over [photos], [size] square. [hidden] is how
  /// many photos did not fit, which the last cell shows over itself.
  Widget _photoCell(List<UrlPreviewImage> photos, int index, double size,
      {int hidden = 0}) {
    final photo = photos[index];
    return Semantics(
      button: true,
      label: hidden > 0
          ? UrlPreviewWidget.promptMediaGridShowMorePhotos(hidden)
          : Lightbox.labelPhotoPosition(index + 1, photos.length),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(4),
        child: InkWell(
          key: ValueKey('url-preview-photo-$index'),
          onTap: () => Lightbox.show(
            context,
            image: photo.full,
            gallery: [for (final photo in photos) photo.full],
            galleryThumbnails: [for (final photo in photos) photo.image],
            galleryAspectRatios: [
              for (final photo in photos) photo.aspectRatio
            ],
            initialIndex: index,
          ),
          child: SizedBox(
            width: size,
            height: size,
            child: Stack(
              fit: StackFit.expand,
              children: [
                Image(
                  image: photo.image,
                  filterQuality: FilterQuality.medium,
                  fit: BoxFit.cover,
                  frameBuilder: _fadeIn,
                  errorBuilder: (_, __, ___) => const SizedBox.shrink(),
                ),
                if (hidden > 0) _hiddenCount(hidden),
              ],
            ),
          ),
        ),
      ),
    );
  }

  /// The dimmed "+N" over a grid's last cell, for the [hidden] items past
  /// it. Its text scales down to fit a small cell.
  Widget _hiddenCount(int hidden) {
    return ExcludeSemantics(
      child: ColoredBox(
        key: const ValueKey('media-grid-hidden-count'),
        color: Colors.black.withValues(alpha: 0.55),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(6),
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Text(
                UrlPreviewWidget.labelMediaGridHiddenCount(hidden),
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 30,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  bool get hasBody =>
      widget.data?.siteName != null ||
      widget.data?.title != null ||
      widget.data?.description != null;

  // Discord-style preview hierarchy: 14 site line, 16 bold title, 14 body,
  // 12 footer link. Applies to every preview (X, YouTube, Instagram, pages).
  Widget body(BuildContext context) {
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    final secondary = theme.colorScheme.secondary;

    return Column(
      mainAxisAlignment: MainAxisAlignment.start,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (widget.data!.siteName != null)
          Text(
            widget.data!.siteName!,
            style: textTheme.labelLarge!.copyWith(
              fontWeight: FontWeight.w400,
              color: secondary,
            ),
            maxLines: 1,
            overflow: TextOverflow.fade,
          ),
        Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (widget.data!.title != null)
              Text(
                widget.data!.title!,
                style: textTheme.titleMedium!.copyWith(
                  fontWeight: FontWeight.w600,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
            if (widget.data!.title != null && widget.data!.description != null)
              const SizedBox(height: 2),
            if (widget.data!.description != null)
              Text(
                widget.data!.description!,
                style: textTheme.bodyMedium!.copyWith(color: secondary),
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
              ),
            const SizedBox(height: 4),
            // Explicit External Link affordance
            InkWell(
              key: const ValueKey('url-preview-external-link'),
              onTap: _openLink,
              borderRadius: BorderRadius.circular(4),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(
                      child: Text(
                        widget.data!.uri.toString(),
                        style: textTheme.bodySmall!.copyWith(
                          color: theme.colorScheme.primary,
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Icon(
                      Icons.open_in_new_rounded,
                      size: 14,
                      color: theme.colorScheme.primary,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  // The X logo (simple-icons), so the card needs no asset.
  static const _xLogoSvg =
      '<svg viewBox="0 0 24 24" xmlns="http://www.w3.org/2000/svg"><path '
      'd="M18.901 1.153h3.68l-8.04 9.19L24 22.846h-7.406l-5.8-7.584-6.638 '
      '7.584H.474l8.6-9.83L0 1.154h7.594l5.243 6.932ZM17.61 20.644h2.039L6.486 '
      '3.24H4.298Z"/></svg>';

  /// iframely's X card: author, text, media, quoted post, date and counts.
  /// The whole card opens the post. The text shows whole, or folded under
  /// a "Show more" button when it is very long ([XPostText]); links,
  /// @mentions and #hashtags in it open on their own. See docs/x-posts.md.
  Widget _buildXCard(XPost post) {
    final theme = Theme.of(context);
    final secondary = theme.colorScheme.secondary;
    final images = widget.data!.images;
    // A grid with a video in it comes first: the photo grid would leave
    // the videos out, and the video thumbnail holds only one of them.
    final Widget? media = post.hasVideoGrid
        ? _xPostMedia(post)
        : images.length > 1
            ? _buildPhotoGrid()
            : images.length == 1
                ? image()
                : isVideo
                    ? _buildVideoThumbnail()
                    : null;

    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: Tile.surfaceContainer(
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            key: const ValueKey('url-preview-card'),
            onTap: _openLink,
            child: Padding(
              padding: const EdgeInsets.all(12.0),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 480),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Expanded(child: _xAuthor(post, radius: 20)),
                        const SizedBox(width: 8),
                        SvgPicture.string(
                          _xLogoSvg,
                          key: const ValueKey('x-logo'),
                          width: 18,
                          height: 18,
                          colorFilter: ColorFilter.mode(
                              theme.colorScheme.onSurface, BlendMode.srcIn),
                        ),
                      ],
                    ),
                    if (post.text.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      XPostText(
                        post.text,
                        name: 'x-post',
                        style: theme.textTheme.bodyMedium,
                        wholeLines: XPostText.postWholeLines,
                        foldedLines: XPostText.postFoldedLines,
                        onOpenLink: _openXLink,
                      ),
                    ],
                    if (media != null) ...[
                      const SizedBox(height: 8),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxHeight: 420),
                        child: media,
                      ),
                    ],
                    if (post.quote != null) ...[
                      const SizedBox(height: 8),
                      _xQuote(post.quote!),
                    ],
                    const SizedBox(height: 8),
                    DefaultTextStyle.merge(
                      style:
                          theme.textTheme.bodySmall!.copyWith(color: secondary),
                      child: IconTheme.merge(
                        data: IconThemeData(size: 15, color: secondary),
                        child: Row(
                          children: [
                            _xCount(Icons.chat_bubble_outline, post.replies),
                            _xCount(Icons.repeat, post.retweets),
                            _xCount(Icons.favorite_border, post.likes),
                            const Spacer(),
                            if (post.createdAt != null)
                              Flexible(
                                flex: 3,
                                child: Text(
                                  _xDateFormat()
                                      .format(post.createdAt!.toLocal()),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// Avatar, display name, verified mark and @handle.
  Widget _xAuthor(XPost post, {required double radius}) {
    final theme = Theme.of(context);
    final avatar = post.avatarUrl;
    return Row(
      children: [
        Avatar(
          radius: radius,
          image: avatar == null ? null : _networkImage(avatar),
          placeholderText: post.authorName,
          placeholderColor: theme.colorScheme.surfaceContainerHighest,
        ),
        const SizedBox(width: 8),
        Flexible(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      post.authorName,
                      style: theme.textTheme.titleSmall!
                          .copyWith(fontWeight: FontWeight.w700),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (post.isVerified)
                    Padding(
                      padding: const EdgeInsets.only(left: 3),
                      child: Icon(
                        Icons.verified,
                        key: const ValueKey('x-verified'),
                        size: 16,
                        // X's colours: gold for organizations (fxtwitter's
                        // name for X's "Business"), grey for governments,
                        // blue otherwise.
                        color: switch (post.verification) {
                          'organization' ||
                          'business' =>
                            const Color(0xFFE2B719),
                          'government' => const Color(0xFF829AAB),
                          _ => const Color(0xFF1D9BF0),
                        },
                      ),
                    ),
                ],
              ),
              Text(
                '@${post.handle}',
                style: theme.textTheme.bodySmall!
                    .copyWith(color: theme.colorScheme.secondary),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _openXLink(Uri link) {
    final open = widget.onOpenXLink;
    if (open != null) return open(link);
    LinkUtils.open(link, context: context);
  }

  ImageProvider _networkImage(Uri url) =>
      widget.networkImage?.call(url) ?? NetworkImage(url.toString());

  /// The quoted post, nested, the way X's official embed draws it: author
  /// and text, then every photo and video edge to edge. Tapping the card
  /// opens the quote; a photo opens the lightbox, a video plays.
  Widget _xQuote(XPost quote) {
    final theme = Theme.of(context);
    return Material(
      color: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(8),
        side: BorderSide(color: theme.colorScheme.outlineVariant),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: const ValueKey('x-quote'),
        onTap: () => _openXLink(quote.url),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Padding(
              padding: const EdgeInsets.all(10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  _xAuthor(quote, radius: 11),
                  if (quote.text.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    XPostText(
                      quote.text,
                      name: 'x-quote',
                      style: theme.textTheme.bodySmall,
                      wholeLines: XPostText.quoteWholeLines,
                      foldedLines: XPostText.quoteFoldedLines,
                    ),
                  ],
                ],
              ),
            ),
            if (quote.media.isNotEmpty) _xQuoteMedia(quote),
          ],
        ),
      ),
    );
  }

  static const double _xQuoteGap = 2;

  // A tall photo or video is cropped to this height rather than letting the
  // quote grow past the card.
  static const double _xQuoteMaxMediaHeight = 300;

  /// The official embed's media grid: one item at its own shape, two side by
  /// side, three as one tall item next to two stacked, four as a 2x2; two to
  /// four always fill a 16:9 box. The cells are [_xMediaCells].
  Widget _xQuoteMedia(XPost quote) {
    final cells = _xMediaCells(quote, name: 'x-quote');

    Widget row(List<int> items) => Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final i in items) ...[
              if (i != items.first) const SizedBox(width: _xQuoteGap),
              Expanded(child: cells[i]),
            ],
          ],
        );

    if (cells.length == 1) {
      final aspectRatio = quote.media.first.aspectRatio ?? 16 / 9;
      return LayoutBuilder(
        key: const ValueKey('x-quote-media'),
        builder: (context, constraints) => SizedBox(
          width: constraints.maxWidth,
          height:
              min(constraints.maxWidth / aspectRatio, _xQuoteMaxMediaHeight),
          child: cells[0],
        ),
      );
    }

    return AspectRatio(
      key: const ValueKey('x-quote-media'),
      aspectRatio: 16 / 9,
      child: switch (cells.length) {
        2 => row([0, 1]),
        3 => Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: cells[0]),
              const SizedBox(width: _xQuoteGap),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: cells[1]),
                    const SizedBox(height: _xQuoteGap),
                    Expanded(child: cells[2]),
                  ],
                ),
              ),
            ],
          ),
        _ => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(child: row([0, 1])),
              const SizedBox(height: _xQuoteGap),
              Expanded(child: row([2, 3])),
            ],
          ),
      },
    );
  }

  /// The linked post's media when a video or GIF is among several items
  /// ([XPost.hasVideoGrid]): a cell for each, in the photo grid's layout,
  /// so no video is left out. The cells are [_xMediaCells].
  Widget _xPostMedia(XPost post) {
    final cells = _xMediaCells(post, name: 'x-post');
    return KeyedSubtree(
      key: const ValueKey('x-post-media'),
      child: _mediaGrid(
        cells.length,
        (index, size) => SizedBox(
          width: size,
          height: size,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: cells[index],
          ),
        ),
      ),
    );
  }

  /// The cells of [post]'s media grid, one for each photo, video and GIF in
  /// post order, four at most. A photo opens the lightbox on itself, paging
  /// through the post's photos; a video or GIF plays in the video dialog.
  /// A post with more than four items (X allows 20) has its fourth dimmed
  /// under "+N". Cells draw small copies of the photos and the lightbox
  /// large ones. Each cell fills the box its layout gives it; [name] starts
  /// the cells' keys ("x-post" for the linked post, "x-quote" for a quote).
  List<Widget> _xMediaCells(XPost post, {required String name}) {
    final media = post.media.take(4).toList();
    final hidden = post.media.length - media.length;
    final photos = post.photos;
    final cells = [
      for (final photo in photos) _networkImage(post.cellImageUrl(photo)!)
    ];
    final gallery = [
      for (final photo in photos) _networkImage(XPhotoSize.large.of(photo.url))
    ];

    void openPhoto(int galleryIndex) => Lightbox.show(
          context,
          image: gallery[galleryIndex],
          gallery: gallery,
          galleryThumbnails: cells,
          galleryAspectRatios: [for (final photo in photos) photo.aspectRatio],
          initialIndex: galleryIndex,
        );

    Widget cell(int i) {
      final item = media[i];
      final galleryIndex = photos.indexOf(item);
      final picture = _xMediaPicture(
          post, item, galleryIndex >= 0 ? cells[galleryIndex] : null);
      if (hidden > 0 && i == media.length - 1) {
        return _xMediaOverflowCell(post, picture,
            name: name,
            from: i,
            hidden: hidden,
            onOpenPhoto:
                galleryIndex >= 0 ? () => openPhoto(galleryIndex) : null);
      }
      if (item.type == XMediaType.photo) {
        return Semantics(
          button: true,
          label: Lightbox.labelPhotoPosition(galleryIndex + 1, photos.length),
          child: InkWell(
            key: ValueKey('$name-photo-$i'),
            onTap: () => openPhoto(galleryIndex),
            child: picture,
          ),
        );
      }
      return _xMediaVideoCell(post, item, picture, name: name, index: i);
    }

    return [for (var i = 0; i < media.length; i++) cell(i)];
  }

  /// One photo or video poster of an X post, cropped to its cell. A photo
  /// is drawn from [photo], the copy the lightbox's gallery also uses while
  /// its large one loads.
  Widget _xMediaPicture(XPost post, XMedia media, ImageProvider? photo) {
    final poster =
        media.type == XMediaType.photo ? null : post.cellImageUrl(media);
    final image = photo ?? (poster == null ? null : _networkImage(poster));
    if (image == null) {
      return ColoredBox(
          color: Theme.of(context).colorScheme.surfaceContainerHighest);
    }
    return Image(
      image: image,
      fit: BoxFit.cover,
      filterQuality: FilterQuality.medium,
      frameBuilder: _fadeIn,
      errorBuilder: (_, __, ___) => const SizedBox.shrink(),
    );
  }

  /// The last cell of an X post's grid when its media does not all fit: the
  /// item dimmed under "+N" for the [hidden] items past it. When this item
  /// and every hidden one are photos, it opens the lightbox on this one,
  /// the rest a step away. When a video or GIF is among them the lightbox
  /// could not reach it, so it opens the post on X instead.
  Widget _xMediaOverflowCell(XPost post, Widget picture,
      {required String name,
      required int from,
      required int hidden,
      VoidCallback? onOpenPhoto}) {
    final onlyPhotos = onOpenPhoto != null &&
        post.media.skip(from).every((m) => m.type == XMediaType.photo);
    return Semantics(
      button: true,
      label: onlyPhotos
          ? UrlPreviewWidget.promptMediaGridShowMorePhotos(hidden)
          : UrlPreviewWidget.promptXQuoteOpenForMore(hidden),
      child: InkWell(
        key: ValueKey('$name-more'),
        onTap: onlyPhotos ? onOpenPhoto : () => _openXLink(post.url),
        child: Stack(
          fit: StackFit.expand,
          children: [picture, _hiddenCount(hidden)],
        ),
      ),
    );
  }

  /// A video or GIF of an X post: its poster under a play mark, with the
  /// video's length or "GIF" in the corner. The whole cell plays it, as a
  /// photo's whole cell opens it. One that came with no file
  /// ([XMedia.canPlay]) is its poster alone, and a tap on it falls to the
  /// card, which opens the post.
  Widget _xMediaVideoCell(XPost post, XMedia media, Widget picture,
      {required String name, required int index}) {
    if (!media.canPlay) return picture;
    final isGif = media.type == XMediaType.gif;
    final duration = media.duration;
    final badge = isGif
        ? _gifBadge
        : duration != null
            ? _formatDuration(duration)
            : null;
    return Semantics(
      button: true,
      label: isGif
          ? UrlPreviewWidget.promptMediaGridPlayGif
          : UrlPreviewWidget.promptMediaGridPlayVideo,
      child: InkWell(
        key: ValueKey('$name-play-$index'),
        onTap: () => _playXVideo(post, media),
        child: Stack(
          fit: StackFit.expand,
          children: [
            picture,
            // The label above says what the cell does; the mark and the
            // badge are its picture.
            ExcludeSemantics(
              child: Center(
                child: Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.7),
                    shape: BoxShape.circle,
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.8),
                      width: 1.5,
                    ),
                  ),
                  child: const Icon(
                    Icons.play_arrow_rounded,
                    color: Colors.white,
                    size: 26,
                  ),
                ),
              ),
            ),
            if (badge != null)
              Positioned(
                bottom: 6,
                left: 6,
                child: ExcludeSemantics(
                  child: Container(
                    key: ValueKey('$name-badge-$index'),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.8),
                      borderRadius: BorderRadius.circular(4),
                    ),
                    child: Text(
                      badge,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Plays [media], one of [post]'s videos or GIFs, in the video dialog.
  Future<void> _playXVideo(XPost post, XMedia media) async {
    final video = TwitterProvider.videoOf(post, media,
        thumbnail: media.thumbnailUrl == null
            ? null
            : _networkImage(media.thumbnailUrl!));
    final opener = widget.onOpenVideo ??
        (context, video, auto) =>
            VideoPlaybackDialog.show(context, video: video, autoplay: auto);
    await opener(context, video, true);
  }

  Widget _xCount(IconData icon, int count) => Padding(
        padding: const EdgeInsets.only(right: 14),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon),
            const SizedBox(width: 4),
            Text(_compactFormat().format(count)),
          ],
        ),
      );
}

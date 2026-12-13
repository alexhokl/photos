import 'package:cached_network_image/cached_network_image.dart';
import 'package:material_ui/material_ui.dart';
import 'package:photos/proto/photos.pb.dart';
import 'package:photos/services/library_service.dart';
import 'package:photos/services/photo_cache_manager.dart';
import 'package:photos/services/service_factory.dart';
import 'package:photos/widgets/cloud_photo_viewer.dart';
import 'package:photos/widgets/settings_page.dart';

enum CloudPhotoGridAction { delete, download, copy, move }

class CloudPhotoGrid extends StatefulWidget {
  final void Function(int selectedCount)? onSelectionChanged;
  final bool isActive;

  /// Creates the gRPC services the grid and its dialogs use.
  final ServiceFactory services;

  const CloudPhotoGrid({
    super.key,
    this.onSelectionChanged,
    this.isActive = true,
    this.services = const ServiceFactory(),
  });

  @override
  State<CloudPhotoGrid> createState() => CloudPhotoGridState();
}

class CloudPhotoGridState extends State<CloudPhotoGrid> {
  List<Photo> _photos = [];
  List<String> _subdirectories = [];
  bool _isLoading = true;
  String? _errorMessage;
  String _currentPrefix = '';
  String? _nextPageToken;
  bool _isLoadingMore = false;
  int _totalCount = 0;
  final Set<String> _selectedObjectIds = {};
  bool _isSelectionMode = false;
  final ScrollController _scrollController = ScrollController();

  // Cache signed URLs to avoid re-generating for each rebuild
  final Map<String, String> _signedUrlCache = {};

  // Cache signed URLs for video thumbnails (keyed by photo.objectId)
  final Map<String, String> _thumbnailSignedUrlCache = {};

  // Guard against duplicate concurrent thumbnail generation for the same video
  final Set<String> _thumbnailGenerationInProgress = {};

  static const int _pageSize = 50;

  bool _hasInitiallyLoaded = false;

  bool get isSelectionMode => _isSelectionMode;
  int get selectedCount => _selectedObjectIds.length;

  /// Returns the current directory prefix being displayed.
  String get currentPrefix => _currentPrefix;

  /// Returns an unmodifiable view of the current photos list.
  List<Photo> get photos => List.unmodifiable(_photos);

  /// Returns an unmodifiable view of the signed URL cache.
  Map<String, String> get signedUrls => Map.unmodifiable(_signedUrlCache);

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    if (widget.isActive) {
      _hasInitiallyLoaded = true;
      _loadInitialData();
    }
  }

  @override
  void didUpdateWidget(CloudPhotoGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.isActive && !_hasInitiallyLoaded) {
      _hasInitiallyLoaded = true;
      _loadInitialData();
    }
  }

  @override
  void dispose() {
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 200) {
      _loadMorePhotos();
    }
  }

  Future<void> _loadInitialData() async {
    try {
      final config = await BackendConfig.load();
      final prefix = config.defaultDirectory.isNotEmpty
          ? (config.defaultDirectory.endsWith('/')
                ? config.defaultDirectory
                : '${config.defaultDirectory}/')
          : '';

      setState(() {
        _currentPrefix = prefix;
      });

      await _loadDirectory(prefix);
    } catch (e) {
      setState(() {
        _errorMessage = 'Failed to load configuration: $e';
        _isLoading = false;
      });
    }
  }

  Future<void> _loadDirectory(String prefix) async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _photos = [];
      _subdirectories = [];
      _nextPageToken = null;
      _totalCount = 0;
      _signedUrlCache.clear();
      _thumbnailSignedUrlCache.clear();
      _thumbnailGenerationInProgress.clear();
      _clearSelection();
    });

    LibraryService? libraryService;
    try {
      final config = await BackendConfig.load();
      libraryService = widget.services.createLibraryService(
        host: config.host,
        port: config.port,
      );

      // Load subdirectories and photos in parallel
      final dirFuture = libraryService.listDirectories(prefix: prefix);
      final photoFuture = libraryService.listPhotos(
        prefix: prefix,
        pageSize: _pageSize,
      );

      final results = await Future.wait([dirFuture, photoFuture]);
      final directories = results[0] as List<String>;
      final photosResult = results[1] as ListPhotosResult;

      if (!mounted) return;

      setState(() {
        _currentPrefix = prefix;
        _subdirectories = directories;
        _photos = photosResult.photos;
        _nextPageToken = photosResult.nextPageToken;
        _totalCount = photosResult.totalCount;
        _isLoading = false;
      });

      // Pre-fetch signed URLs for visible thumbnails
      _fetchSignedUrls(photosResult.photos, config);
    } on LibraryException catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Failed to load photos: ${e.message}';
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = 'Failed to load photos: $e';
        _isLoading = false;
      });
    } finally {
      await libraryService?.dispose();
    }
  }

  Future<void> _loadMorePhotos() async {
    if (_isLoadingMore || _nextPageToken == null) return;

    setState(() {
      _isLoadingMore = true;
    });

    LibraryService? libraryService;
    try {
      final config = await BackendConfig.load();
      libraryService = widget.services.createLibraryService(
        host: config.host,
        port: config.port,
      );

      final result = await libraryService.listPhotos(
        prefix: _currentPrefix,
        pageSize: _pageSize,
        pageToken: _nextPageToken,
      );

      if (!mounted) return;

      setState(() {
        _photos.addAll(result.photos);
        _nextPageToken = result.nextPageToken;
        _isLoadingMore = false;
      });

      _fetchSignedUrls(result.photos, config);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _isLoadingMore = false;
      });
    } finally {
      await libraryService?.dispose();
    }
  }

  /// Returns true if the photo is a DNG raw image.
  bool _isDNG(Photo photo) {
    const dngTypes = {'image/x-adobe-dng', 'image/dng', 'image/x-dng'};
    return dngTypes.contains(photo.contentType.toLowerCase());
  }

  Future<void> _fetchSignedUrls(
    List<Photo> photos,
    BackendConfig config,
  ) async {
    LibraryService? libraryService;
    try {
      libraryService = widget.services.createLibraryService(
        host: config.host,
        port: config.port,
      );

      for (final photo in photos) {
        final isVideo = photo.contentType.startsWith('video/');

        // Fetch signed URL for the main object (used by the full-screen viewer)
        if (!_signedUrlCache.containsKey(photo.objectId)) {
          try {
            final result = await libraryService.generateSignedUrl(
              photo.objectId,
              expirationSeconds: config.signedUrlExpirationSeconds,
            );
            if (mounted) {
              setState(() {
                _signedUrlCache[photo.objectId] = result.signedUrl;
              });
            }
          } catch (_) {
            // Skip individual failures; thumbnail will show placeholder
          }
        }

        // For videos and DNG files, fetch or generate a signed URL for the
        // thumbnail / preview image.
        final isDng = _isDNG(photo);
        if ((isVideo || isDng) &&
            !_thumbnailSignedUrlCache.containsKey(photo.objectId)) {
          if (photo.thumbnailObjectId.isNotEmpty) {
            // Thumbnail already generated — just get a signed URL for it
            try {
              final result = await libraryService.generateSignedUrl(
                photo.thumbnailObjectId,
                expirationSeconds: config.signedUrlExpirationSeconds,
              );
              if (mounted) {
                setState(() {
                  _thumbnailSignedUrlCache[photo.objectId] = result.signedUrl;
                });
              }
            } catch (_) {
              // Skip individual failures; grid cell will fall back to placeholder
            }
          } else if (!_thumbnailGenerationInProgress.contains(photo.objectId)) {
            // No thumbnail yet — ask the server to generate one
            _thumbnailGenerationInProgress.add(photo.objectId);
            try {
              String signedUrl;
              String thumbnailObjectId;
              if (isDng) {
                // DNG: generate JPEG preview via dcraw on the server
                final result = await libraryService.generateDngPreview(
                  photo.objectId,
                );
                signedUrl = result.signedUrl;
                thumbnailObjectId = result.thumbnailObjectId;
              } else {
                // Video: generate thumbnail via ffmpeg on the server
                final result = await libraryService.generateVideoThumbnail(
                  photo.objectId,
                );
                signedUrl = result.signedUrl;
                thumbnailObjectId = result.thumbnailObjectId;
              }
              if (mounted) {
                setState(() {
                  _thumbnailSignedUrlCache[photo.objectId] = signedUrl;
                  // Update the in-memory Photo so future signed-URL refreshes
                  // use the correct thumbnailObjectId without a server round-trip
                  final idx = _photos.indexWhere(
                    (p) => p.objectId == photo.objectId,
                  );
                  if (idx != -1) {
                    _photos[idx] = Photo()
                      ..mergeFromMessage(_photos[idx])
                      ..thumbnailObjectId = thumbnailObjectId;
                  }
                });
              }
            } catch (_) {
              // Server-side failure — leave placeholder
            } finally {
              _thumbnailGenerationInProgress.remove(photo.objectId);
            }
          }
        }
      }
    } finally {
      await libraryService?.dispose();
    }
  }

  void _navigateToDirectory(String directory) {
    final prefix = directory.endsWith('/') ? directory : '$directory/';
    _loadDirectory(prefix);
  }

  void _navigateUp() {
    if (_currentPrefix.isEmpty) return;

    // Remove trailing slash, then find the last slash
    final withoutTrailing = _currentPrefix.endsWith('/')
        ? _currentPrefix.substring(0, _currentPrefix.length - 1)
        : _currentPrefix;
    final lastSlash = withoutTrailing.lastIndexOf('/');

    if (lastSlash == -1) {
      _loadDirectory('');
    } else {
      _loadDirectory(withoutTrailing.substring(0, lastSlash + 1));
    }
  }

  void _navigateToBreadcrumb(int segmentIndex) {
    final segments = _currentPrefix
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList();
    if (segmentIndex < 0) {
      _loadDirectory('');
    } else {
      final path = '${segments.sublist(0, segmentIndex + 1).join('/')}/';
      _loadDirectory(path);
    }
  }

  void _showEditPathDialog() {
    final controller = TextEditingController(text: _currentPrefix);
    final originalPrefix = _currentPrefix;

    showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Edit Path'),
        content: TextField(
          controller: controller,
          decoration: const InputDecoration(
            labelText: 'Directory path',
            hintText: 'e.g., photos/2024/',
            helperText: 'Photos will be moved to the new path',
          ),
          autofocus: true,
          onSubmitted: (value) => Navigator.of(context).pop(value),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(context).pop(controller.text),
            child: const Text('Move'),
          ),
        ],
      ),
    ).then((value) async {
      if (value == null) return;

      // Normalize the path (ensure trailing slash if not empty)
      final newPrefix = value.isEmpty || value.endsWith('/')
          ? value
          : '$value/';

      // If path unchanged, just navigate
      if (newPrefix == originalPrefix) {
        _loadDirectory(newPrefix);
        return;
      }

      // Move photos from original prefix to new prefix
      await _movePhotosToNewPrefix(originalPrefix, newPrefix);
    });
  }

  Future<void> _movePhotosToNewPrefix(
    String sourcePrefix,
    String destinationPrefix,
  ) async {
    // Show progress indicator
    if (!mounted) return;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (context) => const AlertDialog(
        content: Row(
          children: [
            CircularProgressIndicator(),
            SizedBox(width: 16),
            Text('Moving photos...'),
          ],
        ),
      ),
    );

    LibraryService? libraryService;
    int successCount = 0;
    int failureCount = 0;

    try {
      final config = await BackendConfig.load();
      libraryService = widget.services.createLibraryService(
        host: config.host,
        port: config.port,
      );

      // Fetch all photos under sourcePrefix by paginating through all pages
      final List<Photo> photosToMove = [];
      String? pageToken;
      do {
        final result = await libraryService.listPhotos(
          prefix: sourcePrefix,
          pageSize: _pageSize,
          pageToken: pageToken,
        );
        photosToMove.addAll(result.photos);
        pageToken = result.nextPageToken;
      } while (pageToken != null);

      if (photosToMove.isEmpty) {
        if (mounted) Navigator.of(context).pop();
        _loadDirectory(destinationPrefix);
        return;
      }

      for (final photo in photosToMove) {
        try {
          // Extract filename from object_id
          final filename = photo.objectId.split('/').last;
          final destinationObjectId = '$destinationPrefix$filename';

          // Copy to new location
          await libraryService.copyPhoto(photo.objectId, destinationObjectId);

          // Delete original
          await libraryService.deletePhoto(photo.objectId);

          successCount++;
        } catch (_) {
          failureCount++;
        }
      }
    } finally {
      await libraryService?.dispose();
    }

    if (!mounted) return;

    // Dismiss progress dialog
    Navigator.of(context).pop();

    // Show result
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          failureCount == 0
              ? 'Moved $successCount photo${successCount == 1 ? '' : 's'}'
              : 'Moved $successCount, failed $failureCount',
        ),
        duration: const Duration(seconds: 3),
      ),
    );

    // Navigate to new directory
    _loadDirectory(destinationPrefix);
  }

  void _toggleSelection(Photo photo) {
    setState(() {
      if (_selectedObjectIds.contains(photo.objectId)) {
        _selectedObjectIds.remove(photo.objectId);
        if (_selectedObjectIds.isEmpty) {
          _isSelectionMode = false;
        }
      } else {
        _selectedObjectIds.add(photo.objectId);
      }
    });
    widget.onSelectionChanged?.call(_selectedObjectIds.length);
  }

  void _enterSelectionMode(Photo photo) {
    if (_isSelectionMode) return;
    setState(() {
      _isSelectionMode = true;
      _selectedObjectIds.add(photo.objectId);
    });
    widget.onSelectionChanged?.call(_selectedObjectIds.length);
  }

  void _clearSelection() {
    setState(() {
      _selectedObjectIds.clear();
      _isSelectionMode = false;
    });
    widget.onSelectionChanged?.call(0);
  }

  List<Photo> get _selectedPhotos {
    return _photos
        .where((p) => _selectedObjectIds.contains(p.objectId))
        .toList();
  }

  void removePhoto(String objectId) {
    setState(() {
      _photos.removeWhere((p) => p.objectId == objectId);
      _selectedObjectIds.remove(objectId);
      _signedUrlCache.remove(objectId);
      if (_selectedObjectIds.isEmpty) {
        _isSelectionMode = false;
      }
    });
    widget.onSelectionChanged?.call(_selectedObjectIds.length);
  }

  /// Updates a photo's objectId after rename, preserving its position in the list.
  void _updatePhotoObjectId(String oldObjectId, String newObjectId) {
    setState(() {
      final index = _photos.indexWhere((p) => p.objectId == oldObjectId);
      if (index != -1) {
        // Create a new Photo with the updated objectId
        final oldPhoto = _photos[index];
        final newPhoto = Photo()
          ..mergeFromMessage(oldPhoto)
          ..objectId = newObjectId;
        // Extract new filename from objectId
        final newFilename = newObjectId.split('/').last;
        newPhoto.filename = newFilename;
        _photos[index] = newPhoto;

        // Update selection if the photo was selected
        if (_selectedObjectIds.remove(oldObjectId)) {
          _selectedObjectIds.add(newObjectId);
        }

        // Update signed URL cache - keep same URL, just update the key
        final signedUrl = _signedUrlCache.remove(oldObjectId);
        if (signedUrl != null) {
          _signedUrlCache[newObjectId] = signedUrl;
        }
      }
    });
  }

  Future<void> performAction(CloudPhotoGridAction action) async {
    switch (action) {
      case CloudPhotoGridAction.delete:
        await _deleteSelectedPhotos();
        break;
      case CloudPhotoGridAction.download:
        await _downloadSelectedPhotos();
        break;
      case CloudPhotoGridAction.copy:
        await _copyOrMoveSelectedPhotos(move: false);
        break;
      case CloudPhotoGridAction.move:
        await _copyOrMoveSelectedPhotos(move: true);
        break;
    }
  }

  Future<void> _deleteSelectedPhotos() async {
    final selected = _selectedPhotos;
    if (selected.isEmpty) return;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete Photos'),
        content: Text(
          'Delete ${selected.length} photo${selected.length == 1 ? '' : 's'} from cloud storage? This cannot be undone.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    LibraryService? libraryService;
    try {
      final config = await BackendConfig.load();
      libraryService = widget.services.createLibraryService(
        host: config.host,
        port: config.port,
      );

      int successCount = 0;
      int failureCount = 0;

      for (final photo in selected) {
        try {
          await libraryService.deletePhoto(photo.objectId);
          removePhoto(photo.objectId);
          successCount++;
        } catch (_) {
          failureCount++;
        }
      }

      if (!mounted) return;

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            failureCount == 0
                ? 'Deleted $successCount photo${successCount == 1 ? '' : 's'}'
                : 'Deleted $successCount, failed $failureCount',
          ),
          duration: const Duration(seconds: 3),
        ),
      );
    } finally {
      await libraryService?.dispose();
    }
  }

  Future<void> _downloadSelectedPhotos() async {
    final selected = _selectedPhotos;
    if (selected.isEmpty) return;

    for (final photo in selected) {
      if (!mounted) return;
      await showDialog(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => DownloadProgressDialog(
          photo: photo,
          services: widget.services,
          onComplete: (success, error) {
            Navigator.pop(dialogContext);
            if (!mounted) return;
            if (success) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('Saved to device: ${photo.filename}'),
                  duration: const Duration(seconds: 2),
                ),
              );
            } else {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text('Download failed: ${error ?? "Unknown error"}'),
                  backgroundColor: Colors.red,
                  duration: const Duration(seconds: 3),
                ),
              );
            }
          },
        ),
      );
    }
  }

  Future<void> _copyOrMoveSelectedPhotos({required bool move}) async {
    final selected = _selectedPhotos;
    if (selected.isEmpty) return;

    // Show directory picker dialog
    final targetDirectory = await _showDirectoryPickerDialog(
      title: move ? 'Move to Directory' : 'Copy to Directory',
      actionLabel: move ? 'Move' : 'Copy',
    );
    if (targetDirectory == null) return;

    LibraryService? libraryService;
    try {
      final config = await BackendConfig.load();
      libraryService = widget.services.createLibraryService(
        host: config.host,
        port: config.port,
      );

      int successCount = 0;
      int failureCount = 0;

      for (final photo in selected) {
        try {
          // Extract filename from object_id
          final filename = photo.objectId.split('/').last;
          final destPrefix = targetDirectory.endsWith('/')
              ? targetDirectory
              : '$targetDirectory/';
          final destinationObjectId = '$destPrefix$filename';

          await libraryService.copyPhoto(photo.objectId, destinationObjectId);

          if (move) {
            await libraryService.deletePhoto(photo.objectId);
            removePhoto(photo.objectId);
          }

          successCount++;
        } catch (_) {
          failureCount++;
        }
      }

      if (!mounted) return;

      final action = move ? 'Moved' : 'Copied';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            failureCount == 0
                ? '$action $successCount photo${successCount == 1 ? '' : 's'}'
                : '$action $successCount, failed $failureCount',
          ),
          duration: const Duration(seconds: 3),
        ),
      );

      if (!move) {
        _clearSelection();
      }
    } finally {
      await libraryService?.dispose();
    }
  }

  Future<String?> _showDirectoryPickerDialog({
    required String title,
    required String actionLabel,
  }) async {
    if (!mounted) return null;

    return showDialog<String>(
      context: context,
      builder: (context) => _DirectoryPickerDialog(
        title: title,
        actionLabel: actionLabel,
        services: widget.services,
      ),
    );
  }

  Future<void> _onPhotoTap(Photo photo, int index) async {
    final signedUrl = _signedUrlCache[photo.objectId];
    if (signedUrl == null) return;

    // For DNG photos, substitute the preview signed URL so the viewer renders
    // the server-generated JPEG instead of the undecodable raw DNG bytes.
    Map<String, String> viewerSignedUrls = _signedUrlCache;
    if (_isDNG(photo)) {
      final previewUrl = _thumbnailSignedUrlCache[photo.objectId];
      if (previewUrl != null) {
        viewerSignedUrls = Map<String, String>.from(_signedUrlCache)
          ..[photo.objectId] = previewUrl;
      }
    }

    final result = await Navigator.push<CloudPhotoViewerResult>(
      context,
      MaterialPageRoute(
        builder: (context) => CloudPhotoViewer(
          photos: _photos,
          signedUrls: viewerSignedUrls,
          initialIndex: index,
          onDeleted: removePhoto,
          services: widget.services,
        ),
      ),
    );

    if (result == null) return;

    if (result.removed) {
      // The viewer may have been swiped to another photo before removing it
      removePhoto(result.oldObjectId!);
    } else if (result.oldObjectId != null && result.newObjectId != null) {
      // Photo was renamed - update it in place
      _updatePhotoObjectId(result.oldObjectId!, result.newObjectId!);
    }
  }

  Future<void> _refresh() async {
    await _loadDirectory(_currentPrefix);
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Center(child: CircularProgressIndicator());
    }

    if (_errorMessage != null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.cloud_off, size: 64, color: Colors.grey),
              const SizedBox(height: 16),
              Text(
                _errorMessage!,
                textAlign: TextAlign.center,
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              const SizedBox(height: 16),
              ElevatedButton(onPressed: _refresh, child: const Text('Retry')),
            ],
          ),
        ),
      );
    }

    return RefreshIndicator(
      onRefresh: _refresh,
      child: CustomScrollView(
        controller: _scrollController,
        slivers: [
          // Breadcrumb navigation
          SliverToBoxAdapter(child: _buildBreadcrumb()),
          // Subdirectory chips
          if (_subdirectories.isNotEmpty)
            SliverToBoxAdapter(child: _buildDirectoryChips()),
          // Photo grid
          if (_photos.isEmpty && _subdirectories.isEmpty)
            const SliverFillRemaining(
              child: Center(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.cloud_outlined, size: 64, color: Colors.grey),
                    SizedBox(height: 16),
                    Text('No photos in this directory'),
                  ],
                ),
              ),
            )
          else if (_photos.isEmpty)
            const SliverToBoxAdapter(child: SizedBox.shrink())
          else
            SliverPadding(
              padding: const EdgeInsets.all(4),
              sliver: SliverGrid(
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 3,
                  crossAxisSpacing: 4,
                  mainAxisSpacing: 4,
                ),
                delegate: SliverChildBuilderDelegate((context, index) {
                  if (index >= _photos.length) {
                    return const Center(
                      child: Padding(
                        padding: EdgeInsets.all(16.0),
                        child: CircularProgressIndicator(),
                      ),
                    );
                  }

                  final photo = _photos[index];
                  return _CloudPhotoThumbnail(
                    photo: photo,
                    signedUrl: _signedUrlCache[photo.objectId],
                    thumbnailSignedUrl:
                        _thumbnailSignedUrlCache[photo.objectId],
                    isSelected: _selectedObjectIds.contains(photo.objectId),
                    onTap: () {
                      if (_isSelectionMode) {
                        _toggleSelection(photo);
                      } else {
                        _onPhotoTap(photo, index);
                      }
                    },
                    onLongPress: () => _enterSelectionMode(photo),
                  );
                }, childCount: _photos.length + (_isLoadingMore ? 1 : 0)),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBreadcrumb() {
    final segments = _currentPrefix
        .split('/')
        .where((s) => s.isNotEmpty)
        .toList();

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              Expanded(
                child: SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      InkWell(
                        onTap: _currentPrefix.isNotEmpty
                            ? () => _navigateToBreadcrumb(-1)
                            : null,
                        borderRadius: BorderRadius.circular(4),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 4,
                            vertical: 2,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.cloud,
                                size: 18,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                              const SizedBox(width: 4),
                              Text(
                                'Cloud',
                                style: TextStyle(
                                  color: Theme.of(context).colorScheme.primary,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      for (var i = 0; i < segments.length; i++) ...[
                        Icon(
                          Icons.chevron_right,
                          size: 18,
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                        InkWell(
                          onTap: i < segments.length - 1
                              ? () => _navigateToBreadcrumb(i)
                              : null,
                          borderRadius: BorderRadius.circular(4),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 4,
                              vertical: 2,
                            ),
                            child: Text(
                              segments[i],
                              style: TextStyle(
                                color: i < segments.length - 1
                                    ? Theme.of(context).colorScheme.primary
                                    : Theme.of(context).colorScheme.onSurface,
                                fontWeight: i == segments.length - 1
                                    ? FontWeight.w600
                                    : FontWeight.w500,
                              ),
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
              IconButton(
                icon: const Icon(Icons.edit, size: 18),
                tooltip: 'Edit path',
                onPressed: _showEditPathDialog,
                visualDensity: VisualDensity.compact,
              ),
            ],
          ),
          if (!_isLoading)
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  icon: const Icon(Icons.refresh, size: 16),
                  tooltip: 'Refresh',
                  onPressed: () => _loadDirectory(_currentPrefix),
                  visualDensity: VisualDensity.compact,
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  style: IconButton.styleFrom(
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                ),
                const SizedBox(width: 2),
                Text(
                  '$_totalCount items',
                  style: TextStyle(
                    fontSize: 12,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildDirectoryChips() {
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      child: Wrap(
        spacing: 8,
        runSpacing: 8,
        children: _subdirectories.map((dir) {
          // Show only the last segment of the directory path
          final displayName = dir.endsWith('/')
              ? dir.substring(0, dir.length - 1).split('/').last
              : dir.split('/').last;

          return ActionChip(
            avatar: const Icon(Icons.folder, size: 18),
            label: Text(displayName),
            onPressed: () => _navigateToDirectory(dir),
          );
        }).toList(),
      ),
    );
  }
}

class _CloudPhotoThumbnail extends StatelessWidget {
  final Photo photo;
  final String? signedUrl;
  final String? thumbnailSignedUrl;
  final bool isSelected;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;

  const _CloudPhotoThumbnail({
    required this.photo,
    this.signedUrl,
    this.thumbnailSignedUrl,
    this.isSelected = false,
    this.onTap,
    this.onLongPress,
  });

  bool get _isVideo => photo.contentType.startsWith('video/');

  bool get _isDNG {
    const dngTypes = {'image/x-adobe-dng', 'image/dng', 'image/x-dng'};
    return dngTypes.contains(photo.contentType.toLowerCase());
  }

  /// The URL to display as the grid thumbnail image.
  /// For videos with a thumbnailObjectId, use the thumbnail signed URL.
  /// For DNG files with a thumbnailObjectId, use the preview signed URL.
  /// For videos/DNG without a thumbnailObjectId, fall back to the main signed URL.
  /// For non-videos/non-DNG, use the main signed URL directly.
  String? get _gridImageUrl {
    if (_isVideo || _isDNG) {
      if (photo.thumbnailObjectId.isNotEmpty) return thumbnailSignedUrl;
    }
    return signedUrl;
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      onLongPress: onLongPress,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (_gridImageUrl != null)
            CachedNetworkImage(
              imageUrl: _gridImageUrl!,
              cacheManager: PhotoCacheManager.instance,
              fit: BoxFit.cover,
              placeholder: (context, url) => Container(
                color: Colors.grey[300],
                child: const Center(
                  child: SizedBox(
                    width: 24,
                    height: 24,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                ),
              ),
              errorWidget: (context, url, error) => Container(
                color: Colors.grey[300],
                child: const Center(
                  child: Icon(Icons.broken_image, color: Colors.grey),
                ),
              ),
            )
          else
            Container(
              color: Colors.grey[300],
              child: const Center(
                child: SizedBox(
                  width: 24,
                  height: 24,
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              ),
            ),
          // Play icon overlay for videos
          if (_isVideo)
            Center(
              child: Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.5),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.play_arrow,
                  color: Colors.white,
                  size: 32,
                ),
              ),
            ),
          if (isSelected)
            Container(
              color: Colors.blue.withValues(alpha: 0.3),
              child: const Align(
                alignment: Alignment.topRight,
                child: Padding(
                  padding: EdgeInsets.all(4.0),
                  child: Icon(Icons.check_circle, color: Colors.blue, size: 24),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

/// Dialog for selecting a directory with free text input and autocomplete.
class _DirectoryPickerDialog extends StatefulWidget {
  final String title;
  final String actionLabel;
  final ServiceFactory services;

  const _DirectoryPickerDialog({
    required this.title,
    required this.actionLabel,
    required this.services,
  });

  @override
  State<_DirectoryPickerDialog> createState() => _DirectoryPickerDialogState();
}

class _DirectoryPickerDialogState extends State<_DirectoryPickerDialog> {
  final TextEditingController _directoryController = TextEditingController();
  List<String> _directorySuggestions = [];
  bool _isLoadingDirectories = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _loadDirectorySuggestions();
  }

  @override
  void dispose() {
    _directoryController.dispose();
    super.dispose();
  }

  Future<void> _loadDirectorySuggestions() async {
    setState(() {
      _isLoadingDirectories = true;
    });

    try {
      final config = await BackendConfig.load();
      final libraryService = widget.services.createLibraryService(
        host: config.host,
        port: config.port,
      );

      final directories = await libraryService.listDirectories(recursive: true);
      await libraryService.dispose();

      if (mounted) {
        setState(() {
          _directorySuggestions = directories
              .map((d) => d.endsWith('/') ? d : '$d/')
              .toList();
          _isLoadingDirectories = false;
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoadingDirectories = false;
        });
      }
    }
  }

  void _onSubmit() {
    final directory = _directoryController.text.trim();
    if (directory.isEmpty) {
      setState(() {
        _errorText = 'Directory cannot be empty';
      });
      return;
    }
    Navigator.pop(context, directory);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SizedBox(
        width: double.maxFinite,
        child: Autocomplete<String>(
          optionsBuilder: (TextEditingValue textEditingValue) {
            if (_directorySuggestions.isEmpty) {
              return const Iterable<String>.empty();
            }
            final input = textEditingValue.text.toLowerCase();
            if (input.isEmpty) {
              return _directorySuggestions;
            }
            return _directorySuggestions.where(
              (directory) => directory.toLowerCase().contains(input),
            );
          },
          onSelected: (String selection) {
            _directoryController.text = selection;
            setState(() {
              _errorText = null;
            });
          },
          fieldViewBuilder:
              (
                BuildContext context,
                TextEditingController fieldController,
                FocusNode focusNode,
                VoidCallback onFieldSubmitted,
              ) {
                // Keep controllers in sync
                fieldController.addListener(() {
                  _directoryController.text = fieldController.text;
                });
                return TextField(
                  controller: fieldController,
                  focusNode: focusNode,
                  autofocus: true,
                  decoration: InputDecoration(
                    labelText: 'Directory',
                    hintText: 'e.g., photos/2026/vacation',
                    prefixIcon: const Icon(Icons.folder),
                    suffixIcon: _isLoadingDirectories
                        ? const Padding(
                            padding: EdgeInsets.all(12.0),
                            child: SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            ),
                          )
                        : IconButton(
                            icon: const Icon(Icons.refresh),
                            onPressed: _loadDirectorySuggestions,
                            tooltip: 'Refresh directories',
                          ),
                    errorText: _errorText,
                  ),
                  onChanged: (_) {
                    if (_errorText != null) {
                      setState(() {
                        _errorText = null;
                      });
                    }
                  },
                  onSubmitted: (_) => _onSubmit(),
                );
              },
          optionsViewBuilder:
              (
                BuildContext context,
                AutocompleteOnSelected<String> onSelected,
                Iterable<String> options,
              ) {
                return Align(
                  alignment: Alignment.topLeft,
                  child: Material(
                    elevation: 4.0,
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 200),
                      child: ListView.builder(
                        padding: EdgeInsets.zero,
                        shrinkWrap: true,
                        itemCount: options.length,
                        itemBuilder: (BuildContext context, int index) {
                          final option = options.elementAt(index);
                          return ListTile(
                            leading: const Icon(Icons.folder_outlined),
                            title: Text(option),
                            onTap: () => onSelected(option),
                          );
                        },
                      ),
                    ),
                  ),
                );
              },
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        TextButton(onPressed: _onSubmit, child: Text(widget.actionLabel)),
      ],
    );
  }
}

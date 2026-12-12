/// lib/services/metadata_service.dart
library;
// ignore_for_file: avoid_print

import 'package:flutter/foundation.dart';
import '../models/media_item.dart';
import '../providers/settings_provider.dart';
import 'stash_db_service.dart';
import 'anilist_service.dart';
import 'trakt_service.dart';
import 'tmdb_service.dart';
import '../utils/filename_parser.dart';
import 'package:path/path.dart' as p;

class MetadataService {
  final StashDbService _stash = StashDbService();
  final AniListService _ani = AniListService();
  AniListService get aniListService => _ani;
  final TraktService _trakt = TraktService();
  final SettingsProvider settings;
  final TmdbService tmdbService;
  final Map<String, Map<String, dynamic>> _showCache = {};

  MetadataService(this.settings, this.tmdbService);

  Future<MediaItem> enrich(MediaItem item) async {
    final parsed = FilenameParser.parse(item.fileName);
    var working = item.copyWith(
      title: parsed.seriesTitle,
      year: item.year ?? parsed.year,
      season: item.season ?? parsed.season ?? (parsed.episode != null ? 1 : null),
      episode: item.episode ?? parsed.episode,
      type: _inferType(item, parsed),
      showKey: item.showKey ?? _seriesKey(parsed.seriesTitle, item.year ?? parsed.year, null),
    );

    // 0. Manual Override Check (StashDB ID)
    if (item.stashId != null && item.stashId!.isNotEmpty) {
       if (settings.stashEndpoints.any((e) => e.enabled)) {
          // Strip 'stashdb:' prefix if we stored it that way, though usually we'll store raw UUID
          final rawId = item.stashId!.replaceFirst('stashdb:', '');
          final stashItem = await _stash.getScene(rawId, settings.stashEndpoints);
          if (stashItem != null) {
            return item.copyWith(
              title: stashItem.title,
              year: stashItem.year,
              overview: stashItem.overview,
              posterUrl: stashItem.posterUrl,
              backdropUrl: stashItem.backdropUrl,
              isAdult: true, // Force adult if from StashDB
              type: MediaType.scene,
              genres: stashItem.genres,
              cast: stashItem.cast, 
              stashId: rawId, // Persist clean ID
            );
          }
       }
    }

    // 1. Strict Rules Check
    
    // Rule A: Adult Content -> StashDB ONLY
    if (item.isAdult) {
       if (settings.enableAdultContent && settings.stashEndpoints.any((e) => e.enabled)) {
         MediaItem? stashItem;

         // Attempt 1: Performer-first search to reduce false positives
         if (parsed.performers.isNotEmpty) {
            debugPrint('[metadata] strategy=performer-first title="${parsed.seriesTitle}" performer="${parsed.performers.first}" requireMatch=${settings.requirePerformerMatch}');
            stashItem = await _stash.searchSceneByPerformer(
              parsed.seriesTitle,
              parsed.performers.first,
              settings.stashEndpoints,
              requirePerformerMatch: settings.requirePerformerMatch,
            );
         }

         // Attempt 2: Title-only search
          if (stashItem == null) {
            debugPrint('[metadata] strategy=title-only title="${parsed.seriesTitle}"');
            stashItem = await _stash.searchScene(
              parsed.seriesTitle, settings.stashEndpoints);
          }
          
          // Attempt 2: Search by parent folder name (Fallback)
          if (stashItem == null) {
            try {
              String parentDir = '';
              
              // Local File Strategy
              if (item.id.startsWith('onedrive')) {
                  // OneDrive items: filePath is just filename. Use folderPath.
                  // folderPath format: onedrive:ACCOUNT_ID/Path/To/Folder
                  parentDir = p.basename(item.folderPath);
              } else if (item.filePath.isNotEmpty) {
                  // Local items: filePath is absolute path.
                  parentDir = p.basename(p.dirname(item.filePath));
              }

              if (parentDir.isNotEmpty && parentDir != parentDir.toUpperCase() && parentDir != '.') { 
                 print('[metadata] StashDB: Filename search failed for "${parsed.seriesTitle}". Retrying with folder: "$parentDir"');
                 stashItem ??= await _stash.searchScene(
                   parentDir, settings.stashEndpoints);

                 // Attempt 3: Parse parent folder name and search
                 if (stashItem == null) {
                    final parsedFolder = FilenameParser.parse(parentDir);
                    if (parsedFolder.seriesTitle.isNotEmpty && parsedFolder.seriesTitle != parsed.seriesTitle) {
                       print('[metadata] StashDB: Folder search failed. Retrying with parsed folder: "${parsedFolder.seriesTitle}"');
                       stashItem ??= await _stash.searchScene(
                         parsedFolder.seriesTitle, settings.stashEndpoints);
                    }
                 }
              }
            } catch (e) {
              print('[metadata] Error extracting parent folder: $e');
            }
          }

          if (stashItem != null) {
            final stashId = stashItem.stashId ?? (stashItem.id.startsWith('stashdb:') ? stashItem.id.replaceFirst('stashdb:', '') : null);
            return item.copyWith(
              title: stashItem.title,
              year: stashItem.year,
              overview: stashItem.overview,
              posterUrl: stashItem.posterUrl,
              backdropUrl: stashItem.backdropUrl,
              isAdult: true,
              type: MediaType.scene,
              genres: stashItem.genres,
              cast: stashItem.cast, 
              stashId: stashId,
            );
          }
       }
       // If not enabled or not found, return original item. 
       // Do NOT fall through to TMDB/AniList.
       return item;
    }

    // Rule B: Anime -> AniList ONLY
    if (item.isAnime) {
       // Prefer AniList for Anime is implied by "Library Type: Anime"
       var aniCandidate = await _ani.enrichWithAniList(working);
       if (aniCandidate.anilistId != null) {
          return _ensureTypeForTvHints(aniCandidate);
       }
       // If AniList fails, return original item. 
       // User requested "Anime handles metadata nothing else".
       return item;
    }

    // Rule C: Standard Content -> TMDB only (via Trakt/TMDB)
    // If we are here, it's NOT Adult and NOT Anime.
    
    MediaItem base;
    final bool looksLikeEpisode = working.season != null ||
          working.episode != null ||
          working.type == MediaType.tv;

    if (!_trakt.hasKey) {
        base = _ensureTypeForTvHints(working);
    } else {
        final searchTitle = parsed.seriesTitle;

        if (looksLikeEpisode) {
          final cacheKey = _seriesKey(searchTitle, working.year);
          Map<String, dynamic>? meta = _showCache[cacheKey];
          if (meta == null) {
            print('[metadata] Parsed "$searchTitle" S${working.season ?? '-'}E${working.episode ?? '-'}');
            meta = await _trakt.searchShow(searchTitle, year: working.year);
            print('[metadata] Trakt search for "$searchTitle" -> ${meta?['title']} (${meta?['trakt']})');
            final traktId = meta?['trakt'] as int?;
            if (traktId != null) {
              final details = await _trakt.getShowDetails(traktId);
              if (details != null) {
                meta = {...meta ?? {}, ...details};
              }
            }
            if (meta != null) {
              _showCache[cacheKey] = meta;
            }
          }
          if (meta == null) {
            base = _ensureTypeForTvHints(working);
          } else {
            final enriched = _trakt.applyMetadata(working, meta).copyWith(
              showKey: _seriesKey(searchTitle, working.year, meta['trakt'] as int?),
            );
            base = _ensureTypeForTvHints(enriched.copyWith(
              season: enriched.season ?? working.season,
              episode: enriched.episode ?? working.episode,
            ));
          }
        } else {
          // Movie flow
          final meta = await _trakt.searchMovie(searchTitle, year: working.year);
          if (meta == null) {
            base = _ensureTypeForTvHints(working);
          } else {
            base = _trakt.applyMetadata(working.copyWith(type: MediaType.movie), meta);
          }
        }
    }

    // TMDB Enrichment
    final bool tmdbAllowed = settings.hasTmdbKey && settings.tmdbStatus != TmdbKeyStatus.invalid;
    if (!tmdbAllowed || !tmdbService.hasKey) {
      return base;
    }

    try {
      return await tmdbService.enrich(base);
    } catch (e) {
      print('[metadata] TMDB error: $e');
      return base;
    }
  }

  MediaItem _ensureTypeForTvHints(MediaItem item) {
    final looksLikeTv = item.type == MediaType.tv ||
        item.season != null ||
        item.episode != null ||
        item.isAnime;
    if (looksLikeTv && item.type == MediaType.unknown) {
      return item.copyWith(type: MediaType.tv);
    }
    return item;
  }

  MediaType _inferType(MediaItem original, ParsedMediaName parsed) {
    final hasTvMarkers = parsed.season != null || parsed.episode != null || original.season != null || original.episode != null;
    if (hasTvMarkers || original.isAnime) return MediaType.tv;
    return original.type == MediaType.unknown ? MediaType.movie : original.type;
  }

  String _seriesKey(String title, int? year, [int? traktId]) {
    if (traktId != null) return 'trakt:$traktId';
    final base = title.toLowerCase().trim();
    final yr = year?.toString() ?? '';
    return '$base-$yr';
  }
  /// Manual search for StashDB scenes (for Edit Dialog)
  Future<List<MediaItem>> searchManual(String query) async {
    return _stash.searchScenesList(query, settings.stashEndpoints, useRaw: true);
  }
}
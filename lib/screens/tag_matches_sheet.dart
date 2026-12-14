import 'package:flutter/material.dart';

import '../data/acoustid_repository.dart';
import '../icons.dart';
import '../theme.dart';
import '../widgets.dart';

/// Shows the recordings AcoustID matched a song with, or why there are
/// none ([error]). Returns the one the listener picked.
Future<TagMatch?> showTagMatchesSheet(
  BuildContext context, {
  required List<TagMatch> matches,
  String? error,
}) {
  return showModalBottomSheet<TagMatch>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (_) => _TagMatchesSheet(matches: matches, error: error),
  );
}

class _TagMatchesSheet extends StatelessWidget {
  const _TagMatchesSheet({required this.matches, this.error});

  final List<TagMatch> matches;
  final String? error;

  @override
  Widget build(BuildContext context) {
    final message =
        error ??
        (matches.isEmpty
            ? 'No match found. AcoustID only knows recordings someone '
                  'identified before.'
            : null);
    return GlassSheet(
      maxHeightFactor: 0.7,
      header: Padding(
        padding: const EdgeInsets.fromLTRB(24, 10, 24, 6),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Matches',
              style: TextStyle(
                color: AppColors.white,
                fontSize: 18,
                fontWeight: FontWeight.w800,
              ),
            ),
            if (message == null) ...[
              const SizedBox(height: 4),
              Text(
                'Pick one to fill in the title, artist, album and cover.',
                style: TextStyle(
                  color: AppColors.whiteAlpha(0.5),
                  fontSize: 13,
                ),
              ),
            ],
          ],
        ),
      ),
      child: message != null
          ? Padding(
              padding: const EdgeInsets.fromLTRB(24, 8, 24, 28),
              child: Text(
                message,
                style: TextStyle(
                  color: AppColors.whiteAlpha(0.5),
                  fontSize: 14,
                ),
              ),
            )
          : ListView.builder(
              shrinkWrap: true,
              physics: const ClampingScrollPhysics(),
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 12),
              itemCount: matches.length,
              itemBuilder: (context, i) => _MatchRow(
                match: matches[i],
                onTap: () => Navigator.of(context).pop(matches[i]),
              ),
            ),
    );
  }
}

class _MatchRow extends StatelessWidget {
  const _MatchRow({required this.match, required this.onTap});

  final TagMatch match;
  final VoidCallback onTap;

  static const _coverSize = 46.0;

  @override
  Widget build(BuildContext context) {
    final album = match.album;
    final placeholder = AlbumArt(
      gradient: [AppColors.whiteAlpha(0.12), AppColors.whiteAlpha(0.04)],
      size: _coverSize,
      radius: 12,
    );
    final url = match.coverUrl(size: 250);
    return GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: Row(
          children: [
            url == null
                ? placeholder
                : ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: Image.network(
                      url,
                      width: _coverSize,
                      height: _coverSize,
                      fit: BoxFit.cover,
                      errorBuilder: (_, _, _) => placeholder,
                      loadingBuilder: (_, child, progress) =>
                          progress == null ? child : placeholder,
                    ),
                  ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    match.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: AppColors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    album == null ? match.artist : '${match.artist} · $album',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: AppColors.whiteAlpha(0.45),
                      fontSize: 12.5,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 12),
            Text(
              '${(match.score * 100).round()}%',
              style: TextStyle(
                color: AppColors.whiteAlpha(0.5),
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
            const SizedBox(width: 6),
            Icon(
              AppIcons.chevronRight,
              color: AppColors.whiteAlpha(0.35),
              size: 18,
            ),
          ],
        ),
      ),
    );
  }
}

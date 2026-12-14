import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/acoustid_repository.dart';

/// Looks songs' real tags up on AcoustID from their audio.
final acoustIdRepositoryProvider = Provider<AcoustIdRepository>(
  (ref) => AcoustIdRepository(),
);

import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Shared 3x3 rule-of-thirds grid toggle synced between Settings and Camera.
final guideLinesProvider = StateProvider<bool>((ref) => false);

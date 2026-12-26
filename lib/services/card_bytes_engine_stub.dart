import 'card_bytes_reader.dart';

/// Not the web: the Windows and phone apps read cards with their own readers
/// (see CardPhotoReader).
CardBytesEngine? browserCardEngine() => null;

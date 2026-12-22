// models/audio_track.dart
class AudioTrack {
  final int id;
  final String language;
  final String label;
  final int channels;
  final String? codec;
  final int? bitrate;
  final bool isDefault;

  const AudioTrack({
    required this.id,
    required this.language,
    required this.label,
    required this.channels,
    this.codec,
    this.bitrate,
    this.isDefault = false,
  });

  // ✅ Create from JSON (for native communication)
  factory AudioTrack.fromJson(Map<String, dynamic> json) {
    final id = (json['id'] as num?)?.toInt() ?? -1;
    final language = json['language'];
    final label = json['label'];
    final codec = json['codec'];
    return AudioTrack(
      id: id,
      language: language is String ? language : 'Unknown',
      label: label is String ? label : 'Track $id',
      channels: (json['channels'] as num?)?.toInt() ?? 2,
      codec: codec is String ? codec : null,
      bitrate: (json['bitrate'] as num?)?.toInt(),
      isDefault: json['isDefault'] == true,
    );
  }

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'language': language,
      'label': label,
      'channels': channels,
      'codec': codec,
      'bitrate': bitrate,
      'isDefault': isDefault,
    };
  }

  @override
  String toString() {
    return 'AudioTrack(id: $id, language: $language, label: $label)';
  }
}

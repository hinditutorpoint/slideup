import 'package:flutter/material.dart';

enum AiModelCategory {
  noiseReduction,
  vad,
  punctuation,
  captions,
  captionsMulti,
  audioTagging,
  speakerSeg,
  bgRemoval,
  upscaling,
}

@immutable
class AiModelSpec {
  final String id;
  final AiModelCategory category;
  final String title;
  final String modelName;
  final String description;
  final String url;
  final String fileName;
  final int estimatedBytes;

  /// Optional SHA-256 hex digest of the downloaded [fileName]. When present,
  /// [AiModelManager] verifies the archive before promoting it to its final
  /// path. Leave null until a verified digest is published for the model.
  final String? sha256;
  final IconData icon;
  final Color accent;

  const AiModelSpec({
    required this.id,
    required this.category,
    required this.title,
    required this.modelName,
    required this.description,
    required this.url,
    required this.fileName,
    required this.estimatedBytes,
    this.sha256,
    required this.icon,
    required this.accent,
  });

  String get estimatedSizeLabel {
    final mb = estimatedBytes / (1024 * 1024);
    return mb < 10
        ? '${mb.toStringAsFixed(2)} MB'
        : '${mb.toStringAsFixed(1)} MB';
  }

  /// All URLs verified HTTP 200 OK with exact Content-Length sizes.
  static const List<AiModelSpec> catalog = [
    AiModelSpec(
      id: 'noise_reduction_gtcrn',
      category: AiModelCategory.noiseReduction,
      title: 'Noise Reduction',
      modelName: 'GTCRN Speech Enhance (ONNX)',
      description: 'Removes background noise & enhances voice clarity.',
      url:
          'https://github.com/k2-fsa/sherpa-onnx/releases/download/speech-enhancement-models/gtcrn_simple.onnx',
      fileName: 'gtcrn_simple.onnx',
      estimatedBytes: 534774, // 0.51 MB
      icon: Icons.graphic_eq_rounded,
      accent: Color(0xFF10B981),
    ),
    AiModelSpec(
      id: 'auto_cut_silero_vad',
      category: AiModelCategory.vad,
      title: 'Auto-Cut Silence',
      modelName: 'Silero VAD (ONNX)',
      description: 'Detects speech & removes dead-air pauses automatically.',
      url:
          'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx',
      fileName: 'silero_vad.onnx',
      estimatedBytes: 639631, // 0.61 MB
      icon: Icons.content_cut_rounded,
      accent: Color(0xFF06B6D4),
    ),
    AiModelSpec(
      id: 'auto_captions_whisper_multi',
      category: AiModelCategory.captionsMulti,
      title: 'Auto Subtitles (99 Languages)',
      modelName: 'Whisper Tiny Multilingual',
      description:
          'Batch subtitles for English, Hindi & 99 languages. Also covers English.',
      url:
          'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-whisper-tiny.tar.bz2',
      fileName: 'sherpa-onnx-whisper-tiny.tar.bz2',
      estimatedBytes: 116203192, // 110.82 MB
      icon: Icons.subtitles_rounded,
      accent: Color(0xFF7B5CFF),
    ),
    AiModelSpec(
      id: 'auto_captions_streaming',
      category: AiModelCategory.captions,
      title: 'Live Captions · Instant English',
      modelName: 'Streaming Zipformer 20M (INT8)',
      description:
          'Real-time English captions while playing. Download for English videos.',
      url:
          'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-streaming-zipformer-en-20M-2023-02-17.tar.bz2',
      fileName: 'sherpa-onnx-streaming-zipformer-en-20M-2023-02-17.tar.bz2',
      estimatedBytes: 127887156, // 121.96 MB
      icon: Icons.mic_rounded,
      accent: Color(0xFFF59E0B),
    ),
    AiModelSpec(
      id: 'auto_captions_streaming_multi',
      category: AiModelCategory.captionsMulti,
      title: 'Live Captions · Hindi + 40 Languages',
      modelName: 'Dolphin Base CTC (INT8)',
      description:
          'Near-live Hindi, Tamil, Telugu & 40 languages; no English. Enable Multilingual Live Captions.',
      url:
          'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/sherpa-onnx-dolphin-base-ctc-multi-lang-int8-2025-04-02.tar.bz2',
      fileName:
          'sherpa-onnx-dolphin-base-ctc-multi-lang-int8-2025-04-02.tar.bz2',
      estimatedBytes: 80671385, // 76.95 MB (verified HTTP 200 Content-Length)
      icon: Icons.translate_rounded,
      accent: Color(0xFFF59E0B),
    ),
    AiModelSpec(
      id: 'auto_punctuation_en',
      category: AiModelCategory.punctuation,
      title: 'Auto-Punctuation',
      modelName: 'Online Punct (EN)',
      description: 'Automatically adds commas, periods & casing to captions.',
      url:
          'https://github.com/k2-fsa/sherpa-onnx/releases/download/punctuation-models/sherpa-onnx-online-punct-en-2024-08-06.tar.bz2',
      fileName: 'sherpa-onnx-online-punct-en-2024-08-06.tar.bz2',
      estimatedBytes: 30670848, // 29.25 MB
      icon: Icons.spellcheck_rounded,
      accent: Color(0xFF8B5CF6),
    ),
    AiModelSpec(
      id: 'sound_events_ced_tiny',
      category: AiModelCategory.audioTagging,
      title: 'Sound & Event Detection',
      modelName: 'CED Tiny Audio Tagging',
      description: 'Detects music, speech, applause, laughter & sound cues.',
      url:
          'https://github.com/k2-fsa/sherpa-onnx/releases/download/audio-tagging-models/sherpa-onnx-ced-tiny-audio-tagging-2024-04-19.tar.bz2',
      fileName: 'sherpa-onnx-ced-tiny-audio-tagging-2024-04-19.tar.bz2',
      estimatedBytes: 28531753, // 27.21 MB
      icon: Icons.hearing_rounded,
      accent: Color(0xFFEC4899),
    ),
    AiModelSpec(
      id: 'speaker_seg_pyannote',
      category: AiModelCategory.speakerSeg,
      title: 'Speaker Segmentation',
      modelName: 'Pyannote Segmentation 3.0',
      description: 'Speaker boundary detection for podcasts & interviews.',
      url:
          'https://github.com/k2-fsa/sherpa-onnx/releases/download/speaker-segmentation-models/sherpa-onnx-pyannote-segmentation-3-0.tar.bz2',
      fileName: 'sherpa-onnx-pyannote-segmentation-3-0.tar.bz2',
      estimatedBytes: 6962545, // 6.64 MB
      icon: Icons.groups_rounded,
      accent: Color(0xFF14B8A6),
    ),
    AiModelSpec(
      id: 'bg_removal_u2netp',
      category: AiModelCategory.bgRemoval,
      title: 'Background Removal',
      modelName: 'U²-Net Lite (ONNX)',
      description: 'Fast portrait & object cutout model (vision ONNX).',
      url:
          'https://github.com/danielgatis/rembg/releases/download/v0.0.0/u2netp.onnx',
      fileName: 'u2netp.onnx',
      estimatedBytes: 4571791, // 4.36 MB
      icon: Icons.auto_fix_high_rounded,
      accent: Color(0xFFE91E63),
    ),
    AiModelSpec(
      id: 'upscaling_realesrgan_x2',
      category: AiModelCategory.upscaling,
      title: 'Upscaling (2×)',
      modelName: 'Real-ESRGAN x2 Plus (ONNX)',
      description: 'Enhances low-resolution frames & images (vision ONNX).',
      url:
          'https://huggingface.co/huggingworld/onnx-image-models/resolve/main/2x-realesrgan-x2plus.onnx',
      fileName: '2x-realesrgan-x2plus.onnx',
      estimatedBytes: 67192750, // 64.08 MB
      icon: Icons.hd_rounded,
      accent: Color(0xFFF59E0B),
    ),
    AiModelSpec(
      id: 'upscaling_fsrcnnx_x2',
      category: AiModelCategory.upscaling,
      title: 'Live Upscaler (2× GLSL)',
      modelName: 'FSRCNNX x2 (mpv GPU Shader)',
      description:
          'Real-time GPU upscaling shader for Video Player via mpv glsl-shaders.',
      url:
          'https://github.com/igv/FSRCNN-TensorFlow/releases/download/1.1/FSRCNNX_x2_8-0-4-1.glsl',
      fileName: 'FSRCNNX_x2_8-0-4-1.glsl',
      estimatedBytes: 71296, // ~70 KB
      icon: Icons.auto_awesome_rounded,
      accent: Color(0xFF06B6D4),
    ),
    AiModelSpec(
      id: 'upscaling_span_x2',
      category: AiModelCategory.upscaling,
      title: 'SPAN (2×)',
      modelName: 'SPAN x2 ch48 (ONNX)',
      description: 'Fast lightweight 2× upscaler for offline frames/images.',
      url:
          'https://huggingface.co/huggingworld/onnx-image-models/resolve/main/2x-spanx2-ch48.onnx',
      fileName: 'spanx2_ch48.onnx',
      estimatedBytes: 1659067, // ~1.6 MB
      icon: Icons.hd_outlined,
      accent: Color(0xFF38BDF8),
    ),
    AiModelSpec(
      id: 'upscaling_span_x4',
      category: AiModelCategory.upscaling,
      title: 'SPAN (4×)',
      modelName: 'SPAN x4 PurePhoto (ONNX)',
      description: 'Fast lightweight 4× upscaler for offline frames/images.',
      url:
          'https://huggingface.co/huggingworld/onnx-image-models/resolve/main/4xPurePhoto-Span.onnx',
      fileName: 'spanx4.onnx',
      estimatedBytes: 1721421, // ~1.7 MB
      icon: Icons.hd_outlined,
      accent: Color(0xFF0EA5E9),
    ),
    AiModelSpec(
      id: 'upscaling_realesr_compact_x4',
      category: AiModelCategory.upscaling,
      title: 'Real-ESRGAN Compact (4×)',
      modelName: 'realesr-general-x4v3 (ONNX)',
      description:
          'Removes noise & pixelation from old/compressed offline frames.',
      url:
          'https://huggingface.co/CoderViking/realesr-general-x4v3-onnx/resolve/main/realesr-general-x4v3.onnx',
      fileName: 'realesr-general-x4v3.onnx',
      estimatedBytes: 4866417, // ~4.6 MB
      icon: Icons.high_quality_rounded,
      accent: Color(0xFFF97316),
    ),
    AiModelSpec(
      id: 'upscaling_espcn_x2',
      category: AiModelCategory.upscaling,
      title: 'ESPCN (2×)',
      modelName: 'ESPCN x2 (ONNX)',
      description: 'Ultra-small 2× edge-sharpening model for offline use.',
      url:
          'https://github.com/onnx/models/raw/main/validated/vision/super_resolution/sub_pixel_cnn_2016/model/super-resolution-10.onnx',
      fileName: 'ESPCN_x2.onnx',
      estimatedBytes: 240078, // ~234 KB
      icon: Icons.bolt_rounded,
      accent: Color(0xFF10B981),
    ),
    AiModelSpec(
      id: 'upscaling_espcn_x4',
      category: AiModelCategory.upscaling,
      title: 'ClearReality (4×)',
      modelName: 'ClearReality V1 x4 (ONNX)',
      description: 'Compact 4× sharpening & upscaling model for offline use.',
      url:
          'https://huggingface.co/huggingworld/onnx-image-models/resolve/main/4x-ClearRealityV1.onnx',
      fileName: 'ESPCN_x4.onnx',
      estimatedBytes: 1721421, // ~1.7 MB
      icon: Icons.blur_off_rounded,
      accent: Color(0xFFA78BFA),
    ),
  ];

  static AiModelSpec? byId(String id) {
    for (final m in catalog) {
      if (m.id == id) return m;
    }
    return null;
  }
}

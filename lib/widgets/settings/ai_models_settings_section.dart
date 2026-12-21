import 'package:flutter/material.dart';

import '../../core/constants/api.dart';
import '../../features/ai_models/models/ai_model_spec.dart';
import '../../features/ai_models/services/ai_model_manager.dart';
import '../../features/speaker_player/screens/models_screen.dart';
import 'ai_provider_config_card.dart';
import 'settings_section_header.dart';

/// Settings tab where users can download, inspect, or delete on-demand ONNX
/// models for Auto-Captions, Background Removal, Noise Reduction & Upscaling.
class AiModelsSettingsSection extends StatefulWidget {
  const AiModelsSettingsSection({super.key});

  @override
  State<AiModelsSettingsSection> createState() =>
      _AiModelsSettingsSectionState();
}

class _AiModelsSettingsSectionState extends State<AiModelsSettingsSection> {
  final _manager = AiModelManager.instance;
  int _totalBytes = 0;

  @override
  void initState() {
    super.initState();
    _manager.addListener(_onChanged);
    _init();
  }

  Future<void> _init() async {
    try {
      await _manager.refreshAll(force: true);
      final total = await _manager.getTotalDownloadedBytes();
      if (mounted) setState(() => _totalBytes = total);
    } catch (e) {
      debugPrint('AI models settings init failed: $e');
    }
  }

  Future<void> _onChanged() async {
    if (!mounted) return;
    setState(() {});
    try {
      final total = await _manager.getTotalDownloadedBytes();
      if (mounted && total != _totalBytes) {
        setState(() => _totalBytes = total);
      }
    } catch (e) {
      debugPrint('AI models storage total failed: $e');
    }
  }

  @override
  void dispose() {
    _manager.removeListener(_onChanged);
    super.dispose();
  }

  Future<void> _confirmDelete(AiModelSpec spec) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Delete ${spec.title}?'),
        content: Text(
          'This removes ${spec.modelName} from your device to free storage. You can re-download it anytime.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok == true) {
      await _manager.delete(spec);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final usedLabel = _totalBytes > 0
        ? AiModelManager.formatBytes(_totalBytes)
        : '0 MB used';

    return ListView(
      padding: const EdgeInsets.only(bottom: 24),
      children: [
        const SettingsSectionHeader(
          title: 'AI PROVIDER',
          icon: Icons.psychology_outlined,
        ),
        const AiProviderConfigCard(),
        const Divider(height: 24),
        const SettingsSectionHeader(
          title: 'STOCK MEDIA (PIXABAY)',
          icon: Icons.library_music_outlined,
        ),
        const _PixabayKeyCard(),
        const Divider(height: 24),
        const SettingsSectionHeader(
          title: 'ON-DEMAND AI MODELS',
          icon: Icons.auto_awesome_outlined,
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
          child: Row(
            children: [
              const Expanded(
                child: Text(
                  'Models are downloaded only when you need them to keep the app size small.',
                  style: TextStyle(fontSize: 12, color: Colors.grey),
                ),
              ),
              const SizedBox(width: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                decoration: BoxDecoration(
                  color: theme.colorScheme.primary.withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  usedLabel,
                  style: TextStyle(
                    fontSize: 11,
                    fontWeight: FontWeight.w600,
                    color: theme.colorScheme.primary,
                  ),
                ),
              ),
            ],
          ),
        ),
        for (final spec in AiModelSpec.catalog) _buildModelCard(spec, theme),
        const Divider(height: 24),
        const SettingsSectionHeader(
          title: 'MORE SPEECH MODELS',
          icon: Icons.record_voice_over_outlined,
        ),
        ListTile(
          dense: true,
          visualDensity: VisualDensity.compact,
          leading: const Icon(Icons.mic_none_rounded, size: 20),
          title: const Text('TTS & Speech Models'),
          subtitle: const Text('Manage Hindi / English voices & VAD models'),
          trailing: const Icon(Icons.chevron_right, size: 20),
          onTap: () => Navigator.push(
            context,
            MaterialPageRoute(builder: (_) => ModelsScreen()),
          ),
        ),
      ],
    );
  }

  Widget _buildModelCard(AiModelSpec spec, ThemeData theme) {
    final st = _manager.stateFor(spec.id);
    final sizeText = st.isDownloaded && st.fileSizeBytes != null
        ? AiModelManager.formatBytes(st.fileSizeBytes!)
        : '~${spec.estimatedSizeLabel}';

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: theme.dividerColor.withValues(alpha: 0.25)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 38,
                  height: 38,
                  decoration: BoxDecoration(
                    color: spec.accent.withValues(alpha: 0.14),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(spec.icon, size: 20, color: spec.accent),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              spec.title,
                              style: const TextStyle(
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 7,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: st.isDownloaded
                                  ? Colors.green.withValues(alpha: 0.14)
                                  : Colors.grey.withValues(alpha: 0.14),
                              borderRadius: BorderRadius.circular(6),
                            ),
                            child: Text(
                              st.isDownloaded ? 'Ready · $sizeText' : sizeText,
                              style: TextStyle(
                                fontSize: 10.5,
                                fontWeight: FontWeight.w600,
                                color: st.isDownloaded
                                    ? Colors.green
                                    : Colors.grey,
                              ),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 2),
                      Text(
                        spec.modelName,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w500,
                          color: theme.colorScheme.primary,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        spec.description,
                        style: const TextStyle(
                          fontSize: 11.5,
                          color: Colors.grey,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            if (st.isDownloading || st.isExtracting) ...[
              Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: st.isExtracting
                            ? null
                            : (st.progress > 0 ? st.progress : null),
                        minHeight: 6,
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    st.isExtracting
                        ? 'Extracting'
                        : '${(st.progress * 100).round()}%',
                    style: const TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (!st.isExtracting) ...[
                    const SizedBox(width: 4),
                    IconButton(
                      icon: const Icon(Icons.close_rounded, size: 18),
                      tooltip: 'Cancel',
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _manager.cancel(spec.id),
                    ),
                  ],
                ],
              ),
            ] else ...[
              Row(
                children: [
                  if (st.error != null)
                    Expanded(
                      child: Text(
                        st.error!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: Colors.redAccent,
                        ),
                      ),
                    )
                  else
                    const Spacer(),
                  if (st.isDownloaded)
                    OutlinedButton.icon(
                      onPressed: () => _confirmDelete(spec),
                      icon: const Icon(Icons.delete_outline_rounded, size: 16),
                      label: const Text(
                        'Delete',
                        style: TextStyle(fontSize: 12),
                      ),
                      style: OutlinedButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                    )
                  else
                    FilledButton.icon(
                      onPressed: () => _manager.download(spec),
                      icon: const Icon(Icons.download_rounded, size: 16),
                      label: const Text(
                        'Download',
                        style: TextStyle(fontSize: 12),
                      ),
                      style: FilledButton.styleFrom(
                        visualDensity: VisualDensity.compact,
                      ),
                    ),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _PixabayKeyCard extends StatefulWidget {
  const _PixabayKeyCard();

  @override
  State<_PixabayKeyCard> createState() => _PixabayKeyCardState();
}

class _PixabayKeyCardState extends State<_PixabayKeyCard> {
  final _ctrl = TextEditingController();
  bool _obscure = true;
  bool _loading = true;
  bool _saving = false;
  bool _hasSavedKey = false;
  ({bool ok, String text})? _status;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    await Api.loadPixabayKey();
    if (!mounted) return;
    setState(() {
      _hasSavedKey = Api.isConfigured;
      _loading = false;
    });
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    final typed = _ctrl.text.trim();
    if (typed.isEmpty) {
      setState(() {
        _status = (ok: false, text: 'Enter a valid Pixabay API key first.');
      });
      return;
    }
    setState(() {
      _saving = true;
      _status = null;
    });
    try {
      await Api.setUserPixabayKey(typed);
      if (!mounted) return;
      _ctrl.clear();
      setState(() {
        _hasSavedKey = Api.isConfigured;
        _status = (
          ok: true,
          text: 'Pixabay key saved securely. Live stock search enabled.',
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = (ok: false, text: 'Failed to save key: $e'));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _clear() async {
    setState(() {
      _saving = true;
      _status = null;
    });
    try {
      await Api.setUserPixabayKey('');
      if (!mounted) return;
      _ctrl.clear();
      setState(() {
        _hasSavedKey = Api.isConfigured;
        _status = (
          ok: true,
          text: Api.isConfigured
              ? 'Custom key removed (using built-in key).'
              : 'Pixabay key removed. Showing sample fallback.',
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = (ok: false, text: 'Failed to remove key: $e'));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 14, vertical: 5),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: theme.dividerColor.withValues(alpha: 0.25)),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: _loading
            ? const Center(
                child: Padding(
                  padding: EdgeInsets.all(8),
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'Pixabay API Key',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 3,
                        ),
                        decoration: BoxDecoration(
                          color: (_hasSavedKey ? Colors.green : Colors.orange)
                              .withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: Text(
                          _hasSavedKey ? 'Configured' : 'Sample mode',
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: _hasSavedKey ? Colors.green : Colors.orange,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Add your own free API key from pixabay.com/api/docs to search real stock music, images, and videos.',
                    style: TextStyle(fontSize: 11.5, color: Colors.grey),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: _ctrl,
                    obscureText: _obscure,
                    decoration: InputDecoration(
                      isDense: true,
                      border: const OutlineInputBorder(),
                      hintText: _hasSavedKey
                          ? 'Key saved — paste new key to replace'
                          : 'Paste Pixabay API key',
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscure
                              ? Icons.visibility_outlined
                              : Icons.visibility_off_outlined,
                          size: 18,
                        ),
                        onPressed: () => setState(() => _obscure = !_obscure),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      FilledButton.icon(
                        onPressed: _saving ? null : _save,
                        icon: const Icon(Icons.save_outlined, size: 16),
                        label: const Text('Save Key'),
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                      const SizedBox(width: 8),
                      if (Api.hasUserPixabayKey)
                        TextButton.icon(
                          onPressed: _saving ? null : _clear,
                          icon: const Icon(Icons.delete_outline, size: 16),
                          label: const Text('Clear'),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                    ],
                  ),
                  if (_status != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      _status!.text,
                      style: TextStyle(
                        fontSize: 11.5,
                        color: _status!.ok ? Colors.green : Colors.redAccent,
                      ),
                    ),
                  ],
                ],
              ),
      ),
    );
  }
}

import 'package:flutter/material.dart';

import '../../features/ai_models/models/ai_provider_config.dart';
import '../../features/ai_models/services/ai_provider_settings_service.dart';

/// Settings card letting users configure their own LLM provider (Gemini,
/// OpenAI, or any OpenAI-compatible endpoint) with encrypted API key storage.
/// Falls back cleanly to the offline Smart Command Parser when unconfigured.
class AiProviderConfigCard extends StatefulWidget {
  const AiProviderConfigCard({super.key});

  @override
  State<AiProviderConfigCard> createState() => _AiProviderConfigCardState();
}

class _AiProviderConfigCardState extends State<AiProviderConfigCard> {
  final _service = AiProviderSettingsService.instance;
  final _modelCtrl = TextEditingController();
  final _baseUrlCtrl = TextEditingController();
  final _apiKeyCtrl = TextEditingController();

  AiProviderType _provider = AiProviderType.offline;
  bool _hasSavedKey = false;
  bool _useFallback = true;
  bool _obscureKey = true;
  bool _loading = true;
  bool _testing = false;
  bool _saving = false;
  bool _fetchingModels = false;
  List<String> _fetchedModels = const [];
  ({bool ok, String text})? _status;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final cfg = await _service.loadConfig();
    if (!mounted) return;
    setState(() {
      _provider = cfg.provider;
      _modelCtrl.text = cfg.effectiveModel;
      _baseUrlCtrl.text = cfg.effectiveBaseUrl;
      _hasSavedKey = cfg.hasApiKey;
      _useFallback = cfg.useSmartFallback;
      _loading = false;
    });
  }

  @override
  void dispose() {
    _modelCtrl.dispose();
    _baseUrlCtrl.dispose();
    _apiKeyCtrl.dispose();
    super.dispose();
  }

  void _onProviderChanged(AiProviderType? next) {
    if (next == null || next == _provider) return;
    setState(() {
      _provider = next;
      _modelCtrl.text = next.defaultModel;
      _baseUrlCtrl.text = next.defaultBaseUrl;
      _fetchedModels = const [];
      _status = null;
    });
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _status = null;
    });
    try {
      final typedKey = _apiKeyCtrl.text.trim();
      await _service.saveConfig(
        provider: _provider,
        model: _modelCtrl.text,
        baseUrl: _baseUrlCtrl.text,
        useSmartFallback: _useFallback,
        apiKey: typedKey.isNotEmpty ? typedKey : null,
      );
      if (!mounted) return;
      final savedKeyNow = typedKey.isNotEmpty || _hasSavedKey;
      _apiKeyCtrl.clear();
      setState(() {
        _hasSavedKey = savedKeyNow;
        _status = (
          ok: true,
          text: _provider == AiProviderType.offline
              ? 'Saved (using Offline Smart Parser).'
              : 'Configuration saved securely.',
        );
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _status = (ok: false, text: 'Save failed: $e'));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _fetchModels({bool silentOnError = false}) async {
    if (_fetchingModels || !_provider.requiresApiKey) return;
    setState(() => _fetchingModels = true);
    try {
      final typed = _apiKeyCtrl.text.trim();
      final key =
          typed.isNotEmpty ? typed : (await _service.readApiKey() ?? '');
      final res = await _service.fetchModels(
        provider: _provider,
        baseUrl: _baseUrlCtrl.text,
        apiKey: key,
      );
      if (!mounted) return;
      if (res.ok && res.models.isNotEmpty) {
        setState(() {
          _fetchedModels = res.models;
          if (!res.models.contains(_modelCtrl.text.trim())) {
            _modelCtrl.text = res.models.first;
          }
          _status = (
            ok: true,
            text: 'Loaded ${res.models.length} models from provider.',
          );
        });
      } else if (!silentOnError) {
        setState(() {
          _status = (ok: false, text: res.error ?? 'Failed to fetch models.');
        });
      }
    } finally {
      if (mounted) setState(() => _fetchingModels = false);
    }
  }

  Future<void> _test() async {
    setState(() {
      _testing = true;
      _status = null;
    });
    try {
      final typed = _apiKeyCtrl.text.trim();
      final key = typed.isNotEmpty ? typed : (await _service.readApiKey() ?? '');
      final res = await _service.testConnection(
        provider: _provider,
        model: _modelCtrl.text,
        baseUrl: _baseUrlCtrl.text,
        apiKey: key,
      );
      if (!mounted) return;
      setState(() => _status = (ok: res.ok, text: res.message));
      if (res.ok && _provider.requiresApiKey) {
        await _fetchModels(silentOnError: true);
      }
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _removeKey() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Remove API Key?'),
        content: const Text(
          'This deletes your saved API key and switches back to the Offline Smart Parser.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await _service.clearApiKey();
    if (!mounted) return;
    _apiKeyCtrl.clear();
    setState(() {
      _provider = AiProviderType.offline;
      _hasSavedKey = false;
      _status = (ok: true, text: 'API key removed. Using Offline Smart Parser.');
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isCloud = _provider.requiresApiKey;
    final activeBadge = (isCloud && _hasSavedKey)
        ? 'Cloud Active'
        : 'Offline Parser';
    final badgeColor = (isCloud && _hasSavedKey) ? Colors.green : Colors.blueGrey;

    return Card(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(color: theme.dividerColor.withValues(alpha: 0.28)),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        child: _loading
            ? const Center(
                child: Padding(
                  padding: EdgeInsets.all(12),
                  child: CircularProgressIndicator(strokeWidth: 2),
                ),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.psychology_outlined, size: 20),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'AI Editing Assistant',
                          style: TextStyle(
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
                          color: badgeColor.withValues(alpha: 0.14),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Text(
                          activeBadge,
                          style: TextStyle(
                            fontSize: 10.5,
                            fontWeight: FontWeight.w600,
                            color: badgeColor,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  const Text(
                    'Configure an AI provider for smart prompt-based video editing. '
                    'If unconfigured, the built-in Offline Smart Parser is used.',
                    style: TextStyle(fontSize: 11.5, color: Colors.grey),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<AiProviderType>(
                    value: _provider,
                    isDense: true,
                    decoration: const InputDecoration(
                      labelText: 'Provider',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    items: [
                      for (final p in AiProviderType.values)
                        DropdownMenuItem(
                          value: p,
                          child: Text(p.displayName,
                              style: const TextStyle(fontSize: 13)),
                        ),
                    ],
                    onChanged: _onProviderChanged,
                  ),
                  if (isCloud) ...[
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _modelCtrl,
                            style: const TextStyle(fontSize: 13),
                            decoration: const InputDecoration(
                              labelText: 'Model',
                              border: OutlineInputBorder(),
                              isDense: true,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Tooltip(
                          message: 'Fetch available models from provider',
                          child: OutlinedButton(
                            onPressed: _fetchingModels ? null : _fetchModels,
                            style: OutlinedButton.styleFrom(
                              minimumSize: const Size(42, 44),
                              padding: EdgeInsets.zero,
                            ),
                            child: _fetchingModels
                                ? const SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  )
                                : const Icon(Icons.refresh_rounded, size: 18),
                          ),
                        ),
                      ],
                    ),
                    if (_fetchedModels.isNotEmpty) ...[
                      const SizedBox(height: 8),
                      DropdownButtonFormField<String>(
                        key: ValueKey('${_provider.id}_${_fetchedModels.length}'),
                        value:
                            _fetchedModels.contains(_modelCtrl.text.trim())
                                ? _modelCtrl.text.trim()
                                : _fetchedModels.first,
                        isExpanded: true,
                        isDense: true,
                        decoration: InputDecoration(
                          labelText:
                              'Choose Model (${_fetchedModels.length} found)',
                          border: const OutlineInputBorder(),
                          isDense: true,
                        ),
                        items: [
                          for (final m in _fetchedModels)
                            DropdownMenuItem(
                              value: m,
                              child: Text(
                                m,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(fontSize: 12),
                              ),
                            ),
                        ],
                        onChanged: (val) {
                          if (val != null) {
                            setState(() => _modelCtrl.text = val);
                          }
                        },
                      ),
                    ],
                    if (_provider == AiProviderType.custom) ...[
                      const SizedBox(height: 10),
                      TextField(
                        controller: _baseUrlCtrl,
                        style: const TextStyle(fontSize: 13),
                        decoration: const InputDecoration(
                          labelText: 'Base URL (OpenAI-compatible)',
                          hintText: 'https://api.example.com/v1',
                          border: OutlineInputBorder(),
                          isDense: true,
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    TextField(
                      controller: _apiKeyCtrl,
                      obscureText: _obscureKey,
                      style: const TextStyle(fontSize: 13),
                      decoration: InputDecoration(
                        labelText: _hasSavedKey
                            ? 'API Key (saved encrypted — leave blank to keep)'
                            : 'API Key',
                        border: const OutlineInputBorder(),
                        isDense: true,
                        suffixIcon: IconButton(
                          icon: Icon(
                            _obscureKey
                                ? Icons.visibility_off_outlined
                                : Icons.visibility_outlined,
                            size: 18,
                          ),
                          onPressed: () =>
                              setState(() => _obscureKey = !_obscureKey),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    const Text(
                      'Your API key is stored encrypted on this device and sent only to your selected provider.',
                      style: TextStyle(fontSize: 10.5, color: Colors.grey),
                    ),
                  ],
                  const SizedBox(height: 4),
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    dense: true,
                    title: const Text(
                      'Use Offline Smart Parser as fallback',
                      style: TextStyle(fontSize: 12.5),
                    ),
                    value: _useFallback,
                    onChanged: (v) => setState(() => _useFallback = v),
                  ),
                  if (_status != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 8),
                      child: Text(
                        _status!.text,
                        style: TextStyle(
                          fontSize: 11.5,
                          fontWeight: FontWeight.w500,
                          color: _status!.ok ? Colors.green : Colors.redAccent,
                        ),
                      ),
                    ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      FilledButton.icon(
                        onPressed: (_saving || _testing) ? null : _save,
                        icon: _saving
                            ? const SizedBox(
                                width: 14,
                                height: 14,
                                child: CircularProgressIndicator(
                                    strokeWidth: 2, color: Colors.white),
                              )
                            : const Icon(Icons.save_outlined, size: 16),
                        label: const Text('Save',
                            style: TextStyle(fontSize: 12)),
                        style: FilledButton.styleFrom(
                          visualDensity: VisualDensity.compact,
                        ),
                      ),
                      if (isCloud)
                        OutlinedButton.icon(
                          onPressed: (_saving || _testing) ? null : _test,
                          icon: _testing
                              ? const SizedBox(
                                  width: 14,
                                  height: 14,
                                  child: CircularProgressIndicator(
                                      strokeWidth: 2),
                                )
                              : const Icon(Icons.wifi_tethering_rounded,
                                  size: 16),
                          label: const Text('Test',
                              style: TextStyle(fontSize: 12)),
                          style: OutlinedButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                      if (_hasSavedKey)
                        TextButton.icon(
                          onPressed: (_saving || _testing) ? null : _removeKey,
                          icon: const Icon(Icons.key_off_outlined,
                              size: 16, color: Colors.redAccent),
                          label: const Text('Remove Key',
                              style: TextStyle(
                                  fontSize: 12, color: Colors.redAccent)),
                          style: TextButton.styleFrom(
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                    ],
                  ),
                ],
              ),
      ),
    );
  }
}

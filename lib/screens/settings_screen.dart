import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import '../services/map_service.dart';
import '../services/settings_service.dart';
import '../services/storage_picker_service.dart';
import '../theme.dart';

class SettingsScreen extends StatefulWidget {
  final AppTheme currentTheme;
  final Function(AppTheme) onThemeChanged;

  const SettingsScreen({
    super.key,
    required this.currentTheme,
    required this.onThemeChanged,
  });

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  static const MethodChannel _overlayChannel =
      MethodChannel('by.fortydegree.susanin40/overlay');

  SettingsService? _settingsService;
  NavigationSettings _draft = const NavigationSettings();
  bool _canDrawOverlays = false;

  bool _isPickingFile = false;
  bool _isPickingExportDir = false;
  bool _loadingMap = false;
  bool _isMapLoaded = false;
  int? _subFileCount;
  String? _mapError;

  final _gpsIntervalCtrl = TextEditingController();
  final _gpsValidCountCtrl = TextEditingController();
  final _gpsValidRadiusCtrl = TextEditingController();
  final _gpsLostIntervalsCtrl = TextEditingController();
  final _courseLookbackCtrl = TextEditingController();
  final _courseMaxLookbackCtrl = TextEditingController();
  final _courseMinMoveCtrl = TextEditingController();

  final _corridorCtrl = TextEditingController();
  final _corridorEnterRatioCtrl = TextEditingController();
  final _corridorDebounceCtrl = TextEditingController();
  final _corridorSideDegCtrl = TextEditingController();
  final _projWindowCtrl = TextEditingController();
  final _finishRadiusCtrl = TextEditingController();
  final _simplifyTolCtrl = TextEditingController();

  final _warn1Ctrl = TextEditingController();
  final _warn2Ctrl = TextEditingController();
  final _groupRadiusCtrl = TextEditingController();

  @override
  void initState() {
    super.initState();
    _initSettings();
  }

  Future<void> _initSettings() async {
    final service = await SettingsService.create();
    final cur = service.current;
    _settingsService = service;
    _draft = cur;
    _syncControllersFromDraft(cur);

    if (cur.mapFilePath != null && cur.mapFilePath!.isNotEmpty) {
      if (await File(cur.mapFilePath!).exists()) {
        await _openMap(cur.mapFilePath!);
      }
    }
    await _refreshOverlayPermission();
    if (mounted) setState(() {});
  }

  Future<void> _refreshOverlayPermission() async {
    try {
      final ok = await _overlayChannel.invokeMethod<bool>('canDrawOverlays') ?? false;
      if (mounted) setState(() => _canDrawOverlays = ok);
    } catch (_) {}
  }

  Future<void> _requestOverlayPermission() async {
    try {
      await _overlayChannel.invokeMethod<void>('requestOverlayPermission');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      await _refreshOverlayPermission();
    } catch (_) {}
  }

  void _syncControllersFromDraft(NavigationSettings s) {
    _gpsIntervalCtrl.text = s.gpsIntervalSec.toString();
    _gpsValidCountCtrl.text = s.gpsValidCount.toString();
    _gpsValidRadiusCtrl.text = s.gpsValidRadiusM.toStringAsFixed(0);
    _gpsLostIntervalsCtrl.text = s.gpsLostIntervals.toString();
    _courseLookbackCtrl.text = s.courseLookbackN.toString();
    _courseMaxLookbackCtrl.text = s.courseMaxLookbackN.toString();
    _courseMinMoveCtrl.text = s.courseMinMoveM.toStringAsFixed(1);

    _corridorCtrl.text = s.corridorM.toStringAsFixed(0);
    _corridorEnterRatioCtrl.text = s.corridorEnterRatio.toStringAsFixed(2);
    _corridorDebounceCtrl.text = s.corridorDebounceTicks.toString();
    _corridorSideDegCtrl.text = s.corridorSideThresholdDeg.toStringAsFixed(0);
    _projWindowCtrl.text = s.projectionWindowM.toStringAsFixed(0);
    _finishRadiusCtrl.text = s.finishRadiusM.toStringAsFixed(0);
    _simplifyTolCtrl.text = s.simplifyToleranceM.toStringAsFixed(1);

    _warn1Ctrl.text = s.warn1M.toStringAsFixed(0);
    _warn2Ctrl.text = s.warn2M.toStringAsFixed(0);
    _groupRadiusCtrl.text = s.groupRadiusM.toStringAsFixed(0);
  }

  @override
  void dispose() {
    _gpsIntervalCtrl.dispose();
    _gpsValidCountCtrl.dispose();
    _gpsValidRadiusCtrl.dispose();
    _gpsLostIntervalsCtrl.dispose();
    _courseLookbackCtrl.dispose();
    _courseMaxLookbackCtrl.dispose();
    _courseMinMoveCtrl.dispose();
    _corridorCtrl.dispose();
    _corridorEnterRatioCtrl.dispose();
    _corridorDebounceCtrl.dispose();
    _corridorSideDegCtrl.dispose();
    _projWindowCtrl.dispose();
    _finishRadiusCtrl.dispose();
    _simplifyTolCtrl.dispose();
    _warn1Ctrl.dispose();
    _warn2Ctrl.dispose();
    _groupRadiusCtrl.dispose();
    super.dispose();
  }

  Future<void> _pickFile() async {
    setState(() {
      _isPickingFile = true;
      _mapError = null;
      _subFileCount = null;
      _isMapLoaded = false;
    });

    final pick = await StoragePickerService.pickFile(
      context: context,
      title: 'Выберите файл карты (.map)',
      allowedExtensions: const <String>['.map'],
    );

    if (!mounted) return;
    setState(() {
      _isPickingFile = false;
      if (pick.error != null) {
        _mapError = pick.error;
      }
    });

    if (pick.path == null) return;

    _draft = _draft.copyWith(mapFilePath: pick.path);
    await _settingsService?.update(_draft);
    await _openMap(pick.path!);
  }

  Future<void> _pickExportDir() async {
    setState(() => _isPickingExportDir = true);

    final pick = await StoragePickerService.pickDirectory(
      context: context,
      title: 'Выберите каталог сохранения треков',
    );

    if (!mounted) return;
    setState(() => _isPickingExportDir = false);

    if (pick.error != null) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(pick.error!), backgroundColor: Colors.red),
      );
      return;
    }
    if (pick.path == null) return;

    _draft = _draft.copyWith(exportDirUri: pick.path);
    await _settingsService?.update(_draft);
    if (mounted) setState(() {});
  }

  Future<void> _openMap(String path) async {
    setState(() {
      _loadingMap = true;
      _mapError = null;
      _subFileCount = null;
      _isMapLoaded = false;
    });

    final success = await MapService.instance.open(path);
    if (!mounted) return;

    if (success) {
      final info = MapService.instance.mapFile!.getMapHeaderInfo();
      setState(() {
        _subFileCount = info.numberOfSubFiles;
        _isMapLoaded = true;
      });
    } else {
      setState(() => _mapError = 'Ошибка открытия карты');
    }

    if (mounted) setState(() => _loadingMap = false);
  }

  NavigationSettings _collectDraftFromFields() {
    return _draft.copyWith(
      gpsIntervalSec:
          int.tryParse(_gpsIntervalCtrl.text) ?? _draft.gpsIntervalSec,
      gpsValidCount:
          int.tryParse(_gpsValidCountCtrl.text) ?? _draft.gpsValidCount,
      gpsValidRadiusM:
          double.tryParse(_gpsValidRadiusCtrl.text) ?? _draft.gpsValidRadiusM,
      gpsLostIntervals:
          int.tryParse(_gpsLostIntervalsCtrl.text) ?? _draft.gpsLostIntervals,
      courseLookbackN:
          int.tryParse(_courseLookbackCtrl.text) ?? _draft.courseLookbackN,
      courseMaxLookbackN:
          int.tryParse(_courseMaxLookbackCtrl.text) ??
          _draft.courseMaxLookbackN,
      courseMinMoveM:
          double.tryParse(_courseMinMoveCtrl.text) ?? _draft.courseMinMoveM,
      corridorM: double.tryParse(_corridorCtrl.text) ?? _draft.corridorM,
      corridorEnterRatio:
          double.tryParse(_corridorEnterRatioCtrl.text) ??
          _draft.corridorEnterRatio,
      corridorDebounceTicks:
          int.tryParse(_corridorDebounceCtrl.text) ??
          _draft.corridorDebounceTicks,
      corridorSideThresholdDeg:
          double.tryParse(_corridorSideDegCtrl.text) ??
          _draft.corridorSideThresholdDeg,
      projectionWindowM:
          double.tryParse(_projWindowCtrl.text) ?? _draft.projectionWindowM,
      finishRadiusM:
          double.tryParse(_finishRadiusCtrl.text) ?? _draft.finishRadiusM,
      simplifyToleranceM:
          double.tryParse(_simplifyTolCtrl.text) ?? _draft.simplifyToleranceM,
      warn1M: double.tryParse(_warn1Ctrl.text) ?? _draft.warn1M,
      warn2M: double.tryParse(_warn2Ctrl.text) ?? _draft.warn2M,
      groupRadiusM:
          double.tryParse(_groupRadiusCtrl.text) ?? _draft.groupRadiusM,
    );
  }

  Future<void> _saveSettings() async {
    final updated = _collectDraftFromFields();
    final errors = updated.validate();
    setState(() => _draft = updated);

    if (errors.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Ошибка настроек: ${errors.first}'),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    await _settingsService?.update(updated);
    if (!mounted) return;
    ScaffoldMessenger.of(
      context,
    ).showSnackBar(const SnackBar(content: Text('Настройки сохранены')));
  }

  @override
  Widget build(BuildContext context) {
    final mapName = _draft.mapFilePath?.split('/').last;
    final validationWarnings = _collectDraftFromFields().validate();

    return Scaffold(
      appBar: AppBar(
        title: const Text('Настройки'),
        actions: [
          IconButton(
            icon: const Icon(Icons.save),
            tooltip: 'Сохранить',
            onPressed: _saveSettings,
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          ElevatedButton(
            onPressed: (_isPickingFile || _loadingMap) ? null : _pickFile,
            child: Text(
              _isPickingFile
                  ? 'Открытие...'
                  : _loadingMap
                  ? 'Карта загружается...'
                  : _isMapLoaded
                  ? 'Карта загружена'
                  : 'Выбрать карту (.map)',
            ),
          ),
          const SizedBox(height: 8),
          if (_isMapLoaded && mapName != null)
            Text(
              'Карта прочитана: $mapName (слоёв: ${_subFileCount ?? 0})',
              style: const TextStyle(
                fontWeight: FontWeight.w600,
                color: Colors.green,
              ),
            )
          else if (_draft.mapFilePath != null)
            Text('Файл: ${_draft.mapFilePath}'),
          if (!_loadingMap && _mapError != null)
            Text(
              'Ошибка: $_mapError',
              style: const TextStyle(color: Colors.red),
            ),
          const SizedBox(height: 16),
          ElevatedButton(
            onPressed: _isPickingExportDir ? null : _pickExportDir,
            child: Text(
              _isPickingExportDir
                  ? 'Открытие...'
                  : 'Выбрать каталог треков (.gpx)',
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Каталог треков: ${_draft.exportDirUri ?? StoragePickerService.defaultExportDirPath}',
          ),
          const Divider(height: 28),
          const Text(
            'Голос и подсказки',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Голосовые подсказки (TTS)'),
            value: _draft.ttsEnabled,
            onChanged: (v) =>
                setState(() => _draft = _draft.copyWith(ttsEnabled: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Показывать подсказки поверх окон'),
            subtitle: Text(
              _canDrawOverlays
                  ? 'Разрешение «Поверх других окон» активно'
                  : 'Для показа поверх GPX-плеера разрешите отображение поверх окон',
            ),
            value: _draft.overlayBannerEnabled,
            onChanged: (v) async {
              setState(() => _draft = _draft.copyWith(overlayBannerEnabled: v));
              if (v && !_canDrawOverlays) {
                await _requestOverlayPermission();
              }
            },
          ),
          if (_draft.overlayBannerEnabled && !_canDrawOverlays)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: OutlinedButton(
                onPressed: _requestOverlayPermission,
                child: const Text('Выдать разрешение «Поверх других окон»'),
              ),
            ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Геометрические повороты (без нумерации)'),
            value: _draft.geomTurnsEnabled,
            onChanged: (v) =>
                setState(() => _draft = _draft.copyWith(geomTurnsEnabled: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Голосовые сообщения о потере/возврате GPS'),
            value: _draft.gpsMessagesEnabled,
            onChanged: (v) =>
                setState(() => _draft = _draft.copyWith(gpsMessagesEnabled: v)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('Авто-дистанция по скорости'),
            subtitle: const Text(
              'Увеличивает дистанцию первого предупреждения при быстром движении',
            ),
            value: _draft.speedScalingEnabled,
            onChanged: (v) => setState(
              () => _draft = _draft.copyWith(speedScalingEnabled: v),
            ),
          ),
          _NumField(
            label: 'Первое предупреждение (warn_1_m), м',
            ctrl: _warn1Ctrl,
          ),
          _NumField(
            label: 'Второе предупреждение (warn_2_m), м',
            ctrl: _warn2Ctrl,
          ),
          _NumField(
            label: 'Радиус группировки (group_radius_m), м',
            ctrl: _groupRadiusCtrl,
          ),
          const Divider(height: 28),
          const Text(
            'Коридор и маршрут',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          _NumField(
            label: 'Ширина коридора (corridor_m), м',
            ctrl: _corridorCtrl,
          ),
          _NumField(
            label: 'Доля возврата в коридор (0..1)',
            ctrl: _corridorEnterRatioCtrl,
            isDecimal: true,
          ),
          _NumField(
            label: 'Дебаунс коридора, тиков',
            ctrl: _corridorDebounceCtrl,
          ),
          _NumField(
            label: 'Порог стороны «слева/справа», град',
            ctrl: _corridorSideDegCtrl,
          ),
          _NumField(label: 'Окно липкой проекции, м', ctrl: _projWindowCtrl),
          _NumField(label: 'Радиус финиша, м', ctrl: _finishRadiusCtrl),
          _NumField(
            label: 'Допуск упрощения GPX, м',
            ctrl: _simplifyTolCtrl,
            isDecimal: true,
          ),
          const Divider(height: 28),
          const Text(
            'GPS и курс',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          _NumField(
            label: 'Интервал тика GPS (1–10), с',
            ctrl: _gpsIntervalCtrl,
          ),
          _NumField(
            label: 'Окно валидности GPS, фиксов',
            ctrl: _gpsValidCountCtrl,
          ),
          _NumField(
            label: 'Радиус валидности GPS, м',
            ctrl: _gpsValidRadiusCtrl,
          ),
          _NumField(
            label: 'Интервалов до «нет сигнала GPS»',
            ctrl: _gpsLostIntervalsCtrl,
          ),
          _NumField(
            label: 'Мин. окно курса, фиксов',
            ctrl: _courseLookbackCtrl,
          ),
          _NumField(
            label: 'Макс. окно курса, фиксов',
            ctrl: _courseMaxLookbackCtrl,
          ),
          _NumField(
            label: 'Порог «стою», м',
            ctrl: _courseMinMoveCtrl,
            isDecimal: true,
          ),
          if (validationWarnings.isNotEmpty) ...[
            const SizedBox(height: 12),
            for (final w in validationWarnings)
              Text('⚠ $w', style: const TextStyle(color: Colors.deepOrange)),
          ],
          const Divider(height: 28),
          const Text(
            'Оформление',
            style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 8),
          DropdownButton<AppTheme>(
            value: widget.currentTheme,
            isExpanded: true,
            items: AppTheme.values.map((theme) {
              final name = switch (theme) {
                AppTheme.white => 'Белый',
                AppTheme.black => 'Чёрный',
                AppTheme.grey => 'Серый',
              };
              return DropdownMenuItem<AppTheme>(value: theme, child: Text(name));
            }).toList(),
            onChanged: (AppTheme? v) {
              if (v != null) {
                setState(() => _draft = _draft.copyWith(theme: v));
                widget.onThemeChanged(v);
              }
            },
          ),
          const SizedBox(height: 20),
          SizedBox(
            height: 48,
            child: ElevatedButton(
              onPressed: _saveSettings,
              child: const Text(
                'Сохранить настройки',
                style: TextStyle(fontSize: 16),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _NumField extends StatelessWidget {
  final String label;
  final TextEditingController ctrl;
  final bool isDecimal;
  const _NumField({
    required this.label,
    required this.ctrl,
    this.isDecimal = false,
  });
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 10),
      child: TextField(
        controller: ctrl,
        keyboardType: TextInputType.numberWithOptions(decimal: isDecimal),
        decoration: InputDecoration(
          labelText: label,
          border: const OutlineInputBorder(),
          isDense: true,
        ),
      ),
    );
  }
}

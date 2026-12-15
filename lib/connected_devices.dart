import 'package:flutter/material.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'api_service.dart';

class ConnectedDevicesScreen extends StatefulWidget {
  const ConnectedDevicesScreen({super.key});
  @override
  State<ConnectedDevicesScreen> createState() => _ConnectedDevicesScreenState();
}

class _ConnectedDevicesScreenState extends State<ConnectedDevicesScreen> {
  bool _loading = true;
  String? _error;
  List<Map<String, dynamic>> _devices = [];
  bool _working = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final res = await ApiService.getConnectedDevices();
      if (!mounted) return;
      if (ApiService.isSuccess(res)) {
        final data = res['data'];
        final list = data is List
            ? data
            : (data is Map && data['results'] is List
                ? data['results']
                : <dynamic>[]);
        setState(() {
          _devices = list
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
          _loading = false;
        });
      } else {
        setState(() {
          _loading = false;
          _error = res['message']?.toString() ?? 'Could not load devices.';
        });
      }
    } catch (_) {
      if (mounted)
        setState(() {
          _loading = false;
          _error = 'Network error. Please try again.';
        });
    }
  }

  Future<void> _connect() async {
    String type = 'apple_watch';
    final nameCtrl = TextEditingController();
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
          builder: (ctx, setModal) => AlertDialog(
                title: const Text('Register device'),
                content: Column(mainAxisSize: MainAxisSize.min, children: [
                  DropdownButtonFormField<String>(
                    value: type,
                    items: const [
                      DropdownMenuItem(
                          value: 'apple_watch', child: Text('Apple Watch')),
                      DropdownMenuItem(
                          value: 'fitbit', child: Text('Fitbit')),
                      DropdownMenuItem(value: 'garmin', child: Text('Garmin')),
                      DropdownMenuItem(value: 'whoop', child: Text('WHOOP')),
                      DropdownMenuItem(
                          value: 'oura_ring', child: Text('Oura Ring')),
                    ],
                    onChanged: (v) => setModal(() => type = v ?? type),
                    decoration: const InputDecoration(labelText: 'Device type'),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                      controller: nameCtrl,
                      decoration: const InputDecoration(
                          labelText: 'Device name (optional)')),
                  const SizedBox(height: 8),
                  Text(
                      'This registers a device type. Provider authorization/sync depends on backend support.',
                      style:
                          TextStyle(fontSize: 12, color: AppColors.textMedium)),
                ]),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, false),
                      child: const Text('Cancel')),
                  ElevatedButton(
                      onPressed: () => Navigator.pop(ctx, true),
                      child: const Text('Connect')),
                ],
              )),
    );
    if (ok != true) return;
    setState(() => _working = true);
    try {
      final res = await ApiService.connectDevice(
          deviceType: type, deviceName: nameCtrl.text.trim());
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(ApiService.isSuccess(res)
              ? 'Device registered.'
              : (res['message']?.toString() ?? 'Could not connect device.'))));
      await _load();
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Network error.')));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _sync(Map<String, dynamic> d) async {
    final id = d['id']?.toString();
    if (id == null) return;
    setState(() => _working = true);
    try {
      final res = await ApiService.syncDevice(id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(ApiService.isSuccess(res)
              ? 'Sync requested.'
              : (res['message']?.toString() ?? 'Sync failed.'))));
      await _load();
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Network error.')));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  Future<void> _disconnect(Map<String, dynamic> d) async {
    final id = d['id']?.toString();
    if (id == null) return;
    final confirm = await showDialog<bool>(
        context: context,
        builder: (ctx) => AlertDialog(
              title: const Text('Disconnect device?'),
              content: Text(
                  'Disconnect ${d['device_name'] ?? d['device_type'] ?? 'this device'}?'),
              actions: [
                TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text('Cancel')),
                ElevatedButton(
                    onPressed: () => Navigator.pop(ctx, true),
                    child: const Text('Disconnect')),
              ],
            ));
    if (confirm != true) return;
    setState(() => _working = true);
    try {
      final res = await ApiService.disconnectDevice(id);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(ApiService.isSuccess(res)
              ? 'Device disconnected.'
              : (res['message']?.toString() ?? 'Could not disconnect.'))));
      await _load();
    } catch (_) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Network error.')));
    } finally {
      if (mounted) setState(() => _working = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: BackButton(color: AppColors.textDark),
        title: Text('Connected Devices',
            style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w700,
                color: AppColors.textDark)),
        actions: [
          IconButton(
              onPressed: _working ? null : _load,
              icon: const Icon(Icons.refresh)),
        ],
      ),
      body: _loading
          ? const Center(
              child: CircularProgressIndicator(color: AppColors.primary))
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_error != null)
                  Container(
                    padding: const EdgeInsets.all(12),
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                        color: AppColors.riskHigh.withOpacity(0.08),
                        borderRadius: BorderRadius.circular(10)),
                    child: Text(_error!,
                        style: const TextStyle(color: AppColors.riskHigh)),
                  ),
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                      color: AppColors.primary.withOpacity(0.08),
                      borderRadius: BorderRadius.circular(12)),
                  child: Text(
                    'Device registration is not the same as a verified wearable integration. Sync/provider authorization only works when the backend and device contract are configured.',
                    style: TextStyle(
                        fontSize: 13, color: AppColors.textMedium, height: 1.4),
                  ),
                ),
                const SizedBox(height: 16),
                Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Your devices', style: AppTextStyles.sectionHeader),
                      TextButton.icon(
                          onPressed: _working ? null : _connect,
                          icon: const Icon(Icons.add),
                          label: const Text('Connect')),
                    ]),
                const SizedBox(height: 8),
                if (_devices.isEmpty)
                  Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                        color: AppColors.surfaceWhite,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: AppColors.cardBorder)),
                    child: Text('No devices connected yet.',
                        style: TextStyle(color: AppColors.textMedium)),
                  ),
                ..._devices.map((d) {
                  final connected = d['is_connected'] == true;
                  final last = d['last_synced']?.toString();
                  return Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                        color: AppColors.surfaceWhite,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: AppColors.cardBorder)),
                    child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(children: [
                            Icon(connected ? Icons.watch : Icons.watch_off,
                                color: connected
                                    ? AppColors.primary
                                    : AppColors.textLight),
                            const SizedBox(width: 10),
                            Expanded(
                                child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                  Text(
                                      (d['device_name'] ??
                                              d['device_type'] ??
                                              'Device')
                                          .toString(),
                                      style: const TextStyle(
                                          fontWeight: FontWeight.w700)),
                                  Text((d['device_type'] ?? '').toString(),
                                      style: TextStyle(
                                          fontSize: 12,
                                          color: AppColors.textMedium)),
                                ])),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 8, vertical: 4),
                              decoration: BoxDecoration(
                                  color: (connected
                                          ? AppColors.riskLow
                                          : AppColors.textLight)
                                      .withOpacity(0.12),
                                  borderRadius: BorderRadius.circular(10)),
                              child: Text(
                                  connected ? 'Connected' : 'Disconnected',
                                  style: TextStyle(
                                      fontSize: 11,
                                      color: connected
                                          ? AppColors.riskLow
                                          : AppColors.textMedium,
                                      fontWeight: FontWeight.w600)),
                            ),
                          ]),
                          if (last != null && last.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Text('Last synced: $last',
                                style: TextStyle(
                                    fontSize: 12, color: AppColors.textMedium)),
                          ],
                          const SizedBox(height: 10),
                          Row(children: [
                            OutlinedButton(
                                onPressed: _working ? null : () => _sync(d),
                                child: const Text('Sync')),
                            const SizedBox(width: 8),
                            TextButton(
                                onPressed:
                                    _working ? null : () => _disconnect(d),
                                child: const Text('Disconnect')),
                          ]),
                        ]),
                  );
                }),
              ],
            ),
    );
  }
}

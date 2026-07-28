import 'package:flutter/material.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';

class ConnectedDevicesScreen extends StatelessWidget {
  const ConnectedDevicesScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: const BackButton(color: AppColors.textDark),
        title: const Text('Connected Devices',
            style: TextStyle(
                fontSize: 17, fontWeight: FontWeight.w700,
                color: AppColors.textDark)),
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            _buildSection(
              'Currently Connected',
              'Devices that are currently synced with your account.',
              [
                _buildDeviceCard(
                  name: 'iPhone 14 Pro',
                  type: 'Primary Device',
                  lastSync: '2 minutes ago',
                  battery: 85,
                  icon: Icons.smartphone,
                  color: AppColors.primary,
                ),
                const SizedBox(height: 12),
                _buildDeviceCard(
                  name: 'Apple Watch Series 8',
                  type: 'Health Tracker',
                  lastSync: '5 minutes ago',
                  battery: 62,
                  icon: Icons.watch,
                  color: AppColors.riskLow,
                ),
              ],
            ),
            const SizedBox(height: 24),
            _buildSection(
              'Previously Connected',
              'Devices that were previously connected but are currently offline.',
              [
                _buildDeviceCard(
                  name: 'iPad Air',
                  type: 'Tablet',
                  lastSync: '3 days ago',
                  battery: null,
                  icon: Icons.tablet_mac,
                  color: AppColors.textMedium,
                ),
                const SizedBox(height: 12),
                _buildDeviceCard(
                  name: 'Samsung Galaxy S22',
                  type: 'Previous Phone',
                  lastSync: '2 weeks ago',
                  battery: null,
                  icon: Icons.smartphone,
                  color: AppColors.textMedium,
                ),
              ],
            ),
            const SizedBox(height: 24),
            _buildSection(
              'Data Sources',
              'Types of health data we collect from your connected devices.',
              [
                _buildDataSourceItem(
                  'Heart Rate Variability',
                  'From Apple Watch health measurements',
                  Icons.favorite,
                ),
                _buildDataSourceItem(
                  'Sleep Patterns',
                  'Sleep duration and quality metrics',
                  Icons.bedtime,
                ),
                _buildDataSourceItem(
                  'Physical Activity',
                  'Daily steps and exercise minutes',
                  Icons.directions_run,
                ),
                _buildDataSourceItem(
                  'Menstrual Cycle',
                  'Cycle tracking and predictions',
                  Icons.calendar_today,
                ),
              ],
            ),
            const SizedBox(height: 24),
            _buildSection(
              'Privacy & Security',
              'How we protect your device data.',
              [
                _buildPrivacyItem(
                  'End-to-end encryption',
                  'All data transmitted securely',
                  Icons.lock,
                ),
                _buildPrivacyItem(
                  'Local storage',
                  'Sensitive data stored on device',
                  Icons.storage,
                ),
                _buildPrivacyItem(
                  'Data minimization',
                  'Only collect necessary health metrics',
                  Icons.filter_list,
                ),
                _buildPrivacyItem(
                  'User control',
                  'You control what data is shared',
                  Icons.settings,
                ),
              ],
            ),
            const SizedBox(height: 32),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.primary.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.primary.withOpacity(0.3)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Row(
                    children: [
                      Icon(Icons.devices_other, color: AppColors.primary, size: 20),
                      SizedBox(width: 8),
                      Text('Connect a New Device',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w700,
                              color: AppColors.textDark)),
                    ],
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'To connect additional devices, ensure they support health data sharing and follow the device-specific setup instructions.',
                    style: TextStyle(fontSize: 14, color: AppColors.textMedium, height: 1.4),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: () {
                        // TODO: Implement device connection flow
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Device connection coming soon!'),
                            backgroundColor: AppColors.primary,
                          ),
                        );
                      },
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        padding: const EdgeInsets.symmetric(vertical: 12),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                      ),
                      child: const Text('Learn More',
                          style: TextStyle(
                              color: Colors.white, fontWeight: FontWeight.w600)),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
          ],
        ),
      ),
    );
  }

  Widget _buildSection(String title, String description, List<Widget> items) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceWhite,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: const TextStyle(
                  fontSize: 16, fontWeight: FontWeight.w700,
                  color: AppColors.textDark)),
          const SizedBox(height: 4),
          Text(description,
              style: const TextStyle(
                  fontSize: 13, color: AppColors.textMedium, height: 1.4)),
          const SizedBox(height: 16),
          ...items,
        ],
      ),
    );
  }

  Widget _buildDeviceCard({
    required String name,
    required String type,
    required String lastSync,
    int? battery,
    required IconData icon,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: color.withOpacity(0.05),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withOpacity(0.2)),
      ),
      child: Row(
        children: [
          Container(
            width: 40,
            height: 40,
            decoration: BoxDecoration(
              color: color.withOpacity(0.1),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(icon, color: color, size: 20),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(name,
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600,
                        color: AppColors.textDark)),
                const SizedBox(height: 2),
                Text(type,
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.textMedium)),
                const SizedBox(height: 2),
                Text('Last sync: $lastSync',
                    style: const TextStyle(
                        fontSize: 11, color: AppColors.textLight)),
              ],
            ),
          ),
          if (battery != null) ...[
            Column(
              children: [
                Icon(Icons.battery_full, color: _getBatteryColor(battery), size: 16),
                const SizedBox(height: 2),
                Text('$battery%',
                    style: TextStyle(
                        fontSize: 11, color: _getBatteryColor(battery))),
              ],
            ),
          ] else ...[
            const Icon(Icons.cloud_off, color: AppColors.textLight, size: 16),
          ],
        ],
      ),
    );
  }

  Color _getBatteryColor(int battery) {
    if (battery >= 60) return AppColors.riskLow;
    if (battery >= 30) return AppColors.warningAmber;
    return AppColors.riskHigh;
  }

  Widget _buildDataSourceItem(String title, String description, IconData icon) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: AppColors.primary.withOpacity(0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, color: AppColors.primary, size: 16),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600,
                        color: AppColors.textDark)),
                const SizedBox(height: 2),
                Text(description,
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.textMedium)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPrivacyItem(String title, String description, IconData icon) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        children: [
          Container(
            width: 32,
            height: 32,
            decoration: BoxDecoration(
              color: AppColors.riskLow.withOpacity(0.1),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Icon(icon, color: AppColors.riskLow, size: 16),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        fontSize: 14, fontWeight: FontWeight.w600,
                        color: AppColors.textDark)),
                const SizedBox(height: 2),
                Text(description,
                    style: const TextStyle(
                        fontSize: 12, color: AppColors.textMedium)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

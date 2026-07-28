import 'package:flutter/material.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';

class DataPrivacyScreen extends StatelessWidget {
  const DataPrivacyScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: const BackButton(color: AppColors.textDark),
        title: const Text('Privacy & Data',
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
              'Data Collection',
              'We collect only the health data necessary to provide accurate PMOS risk assessments and personalized recommendations.',
              [
                _buildItem('Symptom logs', 'Daily check-in responses about your symptoms'),
                _buildItem('Cycle data', 'Menstrual cycle dates and characteristics'),
                _buildItem('Assessment results', 'Weekly tools and questionnaires'),
                _buildItem('Lab results', 'When you choose to upload them'),
              ],
            ),
            const SizedBox(height: 24),
            _buildSection(
              'How We Use Your Data',
              'Your data is used exclusively for your health monitoring and to improve our AI models.',
              [
                _buildItem('Risk assessment', 'Calculate your PMOS risk score'),
                _buildItem('Personalization', 'Tailor recommendations to you'),
                _buildItem('Research', 'Anonymized data for medical research'),
                _buildItem('Care coordination', 'Share with your healthcare providers'),
              ],
            ),
            const SizedBox(height: 24),
            _buildSection(
              'Data Security',
              'We implement industry-standard security measures to protect your information.',
              [
                _buildItem('Encryption', 'All data is encrypted in transit and at rest'),
                _buildItem('Access control', 'Strict authentication and authorization'),
                _buildItem('Regular audits', 'Continuous security monitoring'),
                _buildItem('Compliance', 'GDPR and HIPAA compliant practices'),
              ],
            ),
            const SizedBox(height: 24),
            _buildSection(
              'Your Rights',
              'You maintain full control over your health data.',
              [
                _buildItem('Access', 'Download all your data at any time'),
                _buildItem('Correction', 'Update or correct your information'),
                _buildItem('Deletion', 'Request permanent deletion of your data'),
                _buildItem('Portability', 'Transfer your data to other services'),
              ],
            ),
            const SizedBox(height: 24),
            _buildSection(
              'Data Sharing',
              'We never sell your data. We only share it in specific circumstances.',
              [
                _buildItem('Healthcare providers', 'With your explicit consent'),
                _buildItem('Research', 'Only after removing all personal identifiers'),
                _buildItem('Legal requirements', 'When required by law'),
                _buildItem('Service providers', 'Only necessary for service delivery'),
              ],
            ),
            const SizedBox(height: 32),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppColors.riskLow.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppColors.riskLow.withOpacity(0.3)),
              ),
              child: const Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.lock_outline, color: AppColors.riskLow, size: 20),
                      SizedBox(width: 8),
                      Text('Your Privacy Matters',
                          style: TextStyle(
                              fontSize: 16, fontWeight: FontWeight.w700,
                              color: AppColors.textDark)),
                    ],
                  ),
                  SizedBox(height: 8),
                  Text(
                    'We are committed to protecting your privacy and ensuring you have control over your health information. If you have any questions about our privacy practices, please don\'t hesitate to contact us.',
                    style: TextStyle(fontSize: 14, color: AppColors.textMedium, height: 1.4),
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

  Widget _buildItem(String title, String description) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            width: 6,
            height: 6,
            margin: const EdgeInsets.only(top: 6),
            decoration: const BoxDecoration(
              color: AppColors.primary,
              shape: BoxShape.circle,
            ),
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
                        fontSize: 12, color: AppColors.textMedium, height: 1.4)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

import 'package:flutter/material.dart';
import 'app_colors.dart';
import 'app_textstyles.dart';
import 'routes.dart';
import 'api_service.dart';

class PhcSettingsScreen extends StatefulWidget {
  const PhcSettingsScreen({super.key});

  @override
  State<PhcSettingsScreen> createState() => _PhcSettingsScreenState();
}

class _PhcSettingsScreenState extends State<PhcSettingsScreen> {
  bool _loading = true;
  bool _saving  = false;
  String? _error;

  // Current PHC/FMC data
  String _hccName  = '';
  String _hccLga   = '';
  String _hccState = '';
  String _hccWard  = '';
  String _fmcName  = '';
  String _fmcLga   = '';
  String _fmcState = '';

  // Change-request form state
  final _descriptionController  = TextEditingController();
  final _requestedHccController = TextEditingController();
  String? _selectedRequestType;
  List<Map<String, dynamic>> _changeRequests = [];

  @override
  void initState() {
    super.initState();
    _loadData();
  }

  @override
  void dispose() {
    _descriptionController.dispose();
    _requestedHccController.dispose();
    super.dispose();
  }

  // ── Data loading ───────────────────────────────────────────────────────────

  Future<void> _loadData() async {
    setState(() { _loading = true; _error = null; });
    try {
      final profileResult = await ApiService.getOnboardingProfile();
      if (ApiService.isSuccess(profileResult)) {
        final data = (profileResult['data'] as Map<String, dynamic>?) ?? {};
        final hcc  = data['registered_hcc_detail'] as Map<String, dynamic>?;
        final fmc  = data['escalation_fmc_detail']  as Map<String, dynamic>?;
        setState(() {
          _hccName  = hcc?['name']  as String? ?? '';
          _hccLga   = hcc?['lga']   as String? ?? '';
          _hccState = hcc?['state'] as String? ?? '';
          _hccWard  = hcc?['ward']  as String? ?? '';
          _fmcName  = fmc?['name']  as String? ?? '';
          _fmcLga   = fmc?['lga']   as String? ?? '';
          _fmcState = fmc?['state'] as String? ?? '';
        });
      }

      final requestsResult = await ApiService.getChangeRequests();
      if (ApiService.isSuccess(requestsResult)) {
        final raw = requestsResult['data']    ??
                    requestsResult['results'] ?? [];
        if (raw is List) {
          setState(() => _changeRequests = raw.cast<Map<String, dynamic>>());
        }
      }
    } catch (_) {
      setState(() => _error = 'Failed to load health centre data.');
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  // ── Submit change request ──────────────────────────────────────────────────

  Future<void> _submitChangeRequest() async {
    if (_selectedRequestType == null ||
        _descriptionController.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Please fill in all required fields.'),
        backgroundColor: AppColors.riskHigh,
      ));
      return;
    }

    setState(() => _saving = true);
    try {
      final result = await ApiService.submitChangeRequest(
        requestType: _selectedRequestType!,
        requestedHcc: _requestedHccController.text.trim().isEmpty
            ? null
            : _requestedHccController.text.trim(),
        description: _descriptionController.text.trim(),
      );

      if (!mounted) return;

      if (ApiService.isSuccess(result)) {
        Navigator.pop(context); // close dialog
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content:
              Text('Change request submitted. We will notify you when it is actioned.'),
          backgroundColor: AppColors.riskLow,
        ));
        _descriptionController.clear();
        _requestedHccController.clear();
        setState(() => _selectedRequestType = null);
        _loadData();
      } else {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          content: Text(
              (result['message'] as String?) ?? 'Failed to submit request.'),
          backgroundColor: AppColors.riskHigh,
        ));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('Network error. Please try again.'),
          backgroundColor: AppColors.riskHigh,
        ));
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  // ══════════════════════════════════════════════════════════════════════════
  // Build
  // ══════════════════════════════════════════════════════════════════════════

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      appBar: AppBar(
        backgroundColor: AppColors.surfaceWhite,
        elevation: 0,
        leading: BackButton(color: AppColors.textDark),
        title: Text(
          'Health Centre Settings',
          style: TextStyle(
              fontSize: 17,
              fontWeight: FontWeight.w700,
              color: AppColors.textDark),
        ),
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _buildError()
              : RefreshIndicator(
                  onRefresh: _loadData,
                  child: SingleChildScrollView(
                    physics: const AlwaysScrollableScrollPhysics(),
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        _buildCurrentCentres(),
                        const SizedBox(height: 24),
                        _buildChangeRequests(),
                        const SizedBox(height: 24),
                        _buildRequestChangeButton(),
                        const SizedBox(height: 16),
                      ],
                    ),
                  ),
                ),
    );
  }

  // ── Error state ────────────────────────────────────────────────────────────

  Widget _buildError() => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Icon(Icons.error_outline,
                size: 48, color: AppColors.riskHigh),
            const SizedBox(height: 16),
            Text(_error!,
                style: TextStyle(
                    fontSize: 16, color: AppColors.textMedium),
                textAlign: TextAlign.center),
            const SizedBox(height: 16),
            ElevatedButton(
              onPressed: _loadData,
              style: ElevatedButton.styleFrom(
                  backgroundColor: AppColors.primary,
                  // Global theme no longer forces full width; keep this CTA
                  // full width like the other primary actions.
                  minimumSize: const Size(double.infinity, 54),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 32, vertical: 12)),
              child: const Text('Retry',
                  style: TextStyle(color: Colors.white)),
            ),
          ]),
        ),
      );

  // ── Current Centres card ───────────────────────────────────────────────────

  Widget _buildCurrentCentres() {
    final hasData = _hccName.isNotEmpty || _fmcName.isNotEmpty;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceWhite,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Current Health Centres',
            style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w700,
                color: AppColors.textDark)),
        const SizedBox(height: 16),
        if (_hccName.isNotEmpty) ...[
          _buildCentreCard(
            title: 'Primary Health Centre',
            name: _hccName,
            location: [_hccWard, _hccLga, _hccState]
                .where((s) => s.isNotEmpty)
                .join(', '),
            icon: Icons.local_hospital,
            color: AppColors.riskLow,
          ),
          const SizedBox(height: 12),
        ],
        if (_fmcName.isNotEmpty)
          _buildCentreCard(
            title: 'Facility Monitoring Centre',
            name: _fmcName,
            location: [_fmcLga, _fmcState]
                .where((s) => s.isNotEmpty)
                .join(', '),
            icon: Icons.account_balance,
            color: AppColors.primary,
          ),
        if (!hasData)
          Text('No health centres registered.',
              style: TextStyle(fontSize: 14, color: AppColors.textMedium)),
      ]),
    );
  }

  Widget _buildCentreCard({
    required String title,
    required String name,
    required String location,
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
      child: Row(children: [
        Container(
          width: 40,
          height: 40,
          decoration: BoxDecoration(
              color: color.withOpacity(0.1),
              borderRadius: BorderRadius.circular(10)),
          child: Icon(icon, color: color, size: 20),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
            Text(title,
                style: TextStyle(
                    fontSize: 12,
                    color: AppColors.textLight,
                    fontWeight: FontWeight.w600)),
            const SizedBox(height: 2),
            Text(name,
                style: TextStyle(
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                    color: AppColors.textDark)),
            if (location.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(location,
                  style: TextStyle(
                      fontSize: 12, color: AppColors.textMedium)),
            ],
          ]),
        ),
      ]),
    );
  }

  // ── Change requests list ───────────────────────────────────────────────────

  Widget _buildChangeRequests() {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: AppColors.surfaceWhite,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.cardBorder),
      ),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text('Change Requests',
                style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                    color: AppColors.textDark)),
            if (_changeRequests.isNotEmpty)
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                    color: AppColors.surfaceLight,
                    borderRadius: BorderRadius.circular(20)),
                child: Text('${_changeRequests.length}',
                    style: TextStyle(
                        fontSize: 12, color: AppColors.textMedium)),
              ),
          ],
        ),
        const SizedBox(height: 16),
        if (_changeRequests.isEmpty)
          Text('No change requests submitted.',
              style:
                  TextStyle(fontSize: 14, color: AppColors.textMedium))
        else
          ..._changeRequests
              .map((r) => _buildRequestItem(r))
              ,
      ]),
    );
  }

  Widget _buildRequestItem(Map<String, dynamic> request) {
    final status = (request['status'] as String? ?? 'pending').toLowerCase();
    final type   = request['request_type'] as String? ?? '';
    final desc   = request['description']  as String? ?? '';
    final date   = request['created_at']   as String?;

    final (statusColor, statusLabel) = switch (status) {
      'approved' || 'resolved' => (AppColors.riskLow,    'Resolved'),
      'rejected'               => (AppColors.riskHigh,   'Rejected'),
      'reviewed'               => (AppColors.primary,     'In Review'),
      _                        => (AppColors.warningAmber,'Pending'),
    };

    final typeLabel = switch (type) {
      'change_hcc'  => 'Change PHC',
      'change_fmc'  => 'Change FMC',
      'change_phc'  => 'Change PHC',
      'correction'  => 'Correction',
      'report_issue'=> 'Issue Report',
      _             => type,
    };

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
          color: AppColors.surfaceLight,
          borderRadius: BorderRadius.circular(10),
          border: Border.all(color: AppColors.cardBorder)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Expanded(
              child: Text(typeLabel,
                  style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w600,
                      color: AppColors.textDark),
                  overflow: TextOverflow.ellipsis),
            ),
            const SizedBox(width: 8),
            Container(
              padding:
                  const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: statusColor.withOpacity(0.1),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(statusLabel,
                  style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      color: statusColor)),
            ),
          ],
        ),
        if (desc.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text(desc,
              style: TextStyle(
                  fontSize: 13, color: AppColors.textMedium)),
        ],
        if (date != null) ...[
          const SizedBox(height: 4),
          Text('Submitted: ${_formatDate(date)}',
              style: TextStyle(
                  fontSize: 11, color: AppColors.textLight)),
        ],
      ]),
    );
  }

  // ── Request change button ──────────────────────────────────────────────────

  Widget _buildRequestChangeButton() => SizedBox(
        width: double.infinity,
        child: ElevatedButton.icon(
          onPressed: _showChangeRequestDialog,
          icon: const Icon(Icons.edit_outlined, size: 18, color: Colors.white),
          label: const Text('Request Change',
              style: TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w600)),
          style: ElevatedButton.styleFrom(
            backgroundColor: AppColors.primary,
            padding: const EdgeInsets.symmetric(vertical: 16),
            shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14)),
          ),
        ),
      );

  // ══════════════════════════════════════════════════════════════════════════
  // Change-request dialog — OVERFLOW FIX
  //
  // The overflow was caused by:
  //   1. DropdownButtonFormField with no isExpanded:true — text escaped bounds
  //   2. No horizontal padding constraint on the dialog content
  //
  // Fixes applied:
  //   • isExpanded: true on the DropdownButtonFormField
  //   • DropdownMenuItem children wrapped in Text with overflow: ellipsis
  //   • Dialog insetPadding explicitly set so dialog never touches screen edge
  //   • content wrapped in ConstrainedBox(maxWidth: screenWidth - 48)
  // ══════════════════════════════════════════════════════════════════════════

  void _showChangeRequestDialog() {
    // Reset state before showing
    _descriptionController.clear();
    _requestedHccController.clear();
    setState(() => _selectedRequestType = null);

    showDialog(
      context: context,
      builder: (dialogContext) {
        return StatefulBuilder(
          builder: (ctx, setDialogState) {
            final screenWidth = MediaQuery.of(ctx).size.width;

            return AlertDialog(
              // ── Prevent dialog from touching screen edges ──────────
              insetPadding: const EdgeInsets.symmetric(
                  horizontal: 20, vertical: 24),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16)),
              titlePadding: const EdgeInsets.fromLTRB(20, 20, 20, 0),
              contentPadding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
              actionsPadding:
                  const EdgeInsets.fromLTRB(20, 8, 20, 16),

              title: const Text(
                'Request Health Centre Change',
                style: TextStyle(
                    fontSize: 17, fontWeight: FontWeight.w700),
              ),

              content: ConstrainedBox(
                // ── Hard cap so content never exceeds dialog width ───
                constraints: BoxConstraints(
                    maxWidth: screenWidth - 40,
                    maxHeight: MediaQuery.of(ctx).size.height * 0.65),
                child: SingleChildScrollView(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [

                      // ── Request type label ─────────────────────────
                      Text(
                        'What would you like to change?',
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: AppColors.textDark),
                      ),
                      const SizedBox(height: 10),

                      // ── FIX: isExpanded:true + ellipsis on items ───
                      DropdownButtonFormField<String>(
                        value: _selectedRequestType,
                        isExpanded: true,          // ← KEY FIX #1
                        decoration: InputDecoration(
                          hintText: 'Select request type',
                          hintStyle: TextStyle(
                              fontSize: 14,
                              color: AppColors.textHint),
                          contentPadding:
                              const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 14),
                          border: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.circular(10),
                              borderSide: BorderSide(
                                  color: AppColors.inputBorder)),
                          enabledBorder: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.circular(10),
                              borderSide: BorderSide(
                                  color: AppColors.inputBorder)),
                          focusedBorder: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.circular(10),
                              borderSide: const BorderSide(
                                  color: AppColors.primary,
                                  width: 1.5)),
                        ),
                        // ← KEY FIX #2: overflow on each item text
                        items: const [
                          DropdownMenuItem(
                            value: 'change_hcc',
                            child: Text(
                              'Change Primary Health Centre',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 14),
                            ),
                          ),
                          DropdownMenuItem(
                            value: 'change_fmc',
                            child: Text(
                              'Change Facility Monitoring Centre',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 14),
                            ),
                          ),
                          DropdownMenuItem(
                            value: 'correction',
                            child: Text(
                              'Correct Centre Information',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 14),
                            ),
                          ),
                          DropdownMenuItem(
                            value: 'other',
                            child: Text(
                              'Other Request',
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(fontSize: 14),
                            ),
                          ),
                        ],
                        onChanged: (value) {
                          // Must call setDialogState to rebuild INSIDE dialog
                          setDialogState(
                              () => _selectedRequestType = value);
                        },
                      ),

                      // ── Optional PHC name field (change_hcc only) ──
                      if (_selectedRequestType == 'change_hcc') ...[
                        const SizedBox(height: 16),
                        Text(
                          'New Primary Health Centre (optional)',
                          style: TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                              color: AppColors.textDark),
                        ),
                        const SizedBox(height: 8),
                        TextField(
                          controller: _requestedHccController,
                          style: const TextStyle(fontSize: 14),
                          decoration: InputDecoration(
                            hintText: 'Enter new PHC name',
                            hintStyle: TextStyle(
                                fontSize: 14,
                                color: AppColors.textHint),
                            contentPadding:
                                const EdgeInsets.symmetric(
                                    horizontal: 14, vertical: 14),
                            border: OutlineInputBorder(
                                borderRadius:
                                    BorderRadius.circular(10)),
                            enabledBorder: OutlineInputBorder(
                                borderRadius:
                                    BorderRadius.circular(10),
                                borderSide: BorderSide(
                                    color: AppColors.inputBorder)),
                            focusedBorder: OutlineInputBorder(
                                borderRadius:
                                    BorderRadius.circular(10),
                                borderSide: const BorderSide(
                                    color: AppColors.primary,
                                    width: 1.5)),
                          ),
                        ),
                      ],

                      // ── Description ────────────────────────────────
                      const SizedBox(height: 16),
                      Text(
                        'Description',
                        style: TextStyle(
                            fontSize: 14,
                            fontWeight: FontWeight.w500,
                            color: AppColors.textDark),
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _descriptionController,
                        maxLines: 3,
                        style: const TextStyle(fontSize: 14),
                        decoration: InputDecoration(
                          hintText:
                              'Describe your change request...',
                          hintStyle: TextStyle(
                              fontSize: 14,
                              color: AppColors.textHint),
                          contentPadding: const EdgeInsets.all(14),
                          border: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.circular(10)),
                          enabledBorder: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.circular(10),
                              borderSide: BorderSide(
                                  color: AppColors.inputBorder)),
                          focusedBorder: OutlineInputBorder(
                              borderRadius:
                                  BorderRadius.circular(10),
                              borderSide: const BorderSide(
                                  color: AppColors.primary,
                                  width: 1.5)),
                        ),
                      ),
                      const SizedBox(height: 4),
                    ],
                  ),
                ),
              ),

              // ── Action buttons ─────────────────────────────────────
              actions: [
                Row(children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.pop(dialogContext),
                      style: OutlinedButton.styleFrom(
                        side: BorderSide(
                            color: AppColors.cardBorder),
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                        padding: const EdgeInsets.symmetric(
                            vertical: 12),
                      ),
                      child: Text('Cancel',
                          style: TextStyle(
                              color: AppColors.textDark,
                              fontWeight: FontWeight.w600)),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: _saving
                          ? null
                          : _submitChangeRequest,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppColors.primary,
                        shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(10)),
                        padding: const EdgeInsets.symmetric(
                            vertical: 12),
                      ),
                      child: _saving
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white))
                          : const Text('Submit',
                              style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w600,
                                  fontSize: 15)),
                    ),
                  ),
                ]),
              ],
            );
          },
        );
      },
    );
  }

  // ── Helpers ────────────────────────────────────────────────────────────────

  String _formatDate(String iso) {
    try {
      final d = DateTime.parse(iso);
      return '${d.day}/${d.month}/${d.year}';
    } catch (_) {
      return '';
    }
  }
}
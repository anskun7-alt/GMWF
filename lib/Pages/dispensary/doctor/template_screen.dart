// lib/pages/dispensary/doctor/template_screen.dart
import 'package:gmwf/utils/dispose_after_close.dart';
import 'package:gmwf/utils/quiet_log.dart';
import 'package:flutter/material.dart';
import 'package:gmwf/widgets/gmwf_select.dart';
import 'package:gmwf/design/tokens/comfort_colors.dart';
import 'package:gmwf/design/components/app_toast.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:gmwf/services/local_storage_service.dart';
import 'package:gmwf/services/master_proforma_service.dart';
import 'package:gmwf/services/stock/stock_pool.dart';
import 'package:gmwf/services/stock/stock_reader.dart';
import 'doctor_right_panel.dart' show DoctorDeskDialog;

/// Doctor Prescription Templates & Disease Presets Manager.
class TemplateScreen extends StatefulWidget {
  final String branchId;
  final String doctorName;

  const TemplateScreen({
    super.key,
    this.branchId = 'main_branch',
    this.doctorName = 'Doctor',
  });

  @override
  State<TemplateScreen> createState() => _TemplateScreenState();
}

class _TemplateScreenState extends State<TemplateScreen> {
  Color get _teal => context.comfort.brand;
  Color get _tealLight => context.comfort.brandSoft;

  /// Chip colour of a template category ('tone' key), from the theme.
  Color _toneColor(GComfortColors c, Object? tone) => switch (tone) {
        'warning' => c.warning,
        'info' => c.info,
        'muted' => c.textMuted,
        _ => c.brand,
      };

  // Form State
  final TextEditingController _complaintCtrl = TextEditingController();
  final TextEditingController _diagnosisCtrl = TextEditingController();
  int _daysOfMedicine = 1;

  List<Map<String, dynamic>> _prescriptions = [];
  List<Map<String, dynamic>> _labResults = [];

  // Live Inventory
  List<Map<String, dynamic>> _inventory = [];
  bool _isLoadingInventory = true;

  // Active Template Library
  late List<Map<String, dynamic>> _templates;

  @override
  void initState() {
    super.initState();
    _initTemplates();
    _loadDispensaryInventory();
  }

  void _initTemplates() {
    _templates = [
      {
        'id': 'tpl_flu',
        'name': 'Viral Flu / URTI',
        'category': 'General',
        'icon': FontAwesomeIcons.headSideCough,
        'tone': 'brand',
        'complaint': 'Fever, sore throat, running nose and body aches for 2 days.',
        'diagnosis': 'Acute Viral Upper Respiratory Tract Infection (URTI)',
        'defaultDays': 1,
        'medicines': [
          {
            'name': 'Paracetamol 500mg',
            'type': 'Tablet',
            'dose': '1+1+1',
            'frequency': 'TDS (8 Hourly)',
            'instructions': 'After meals',
            'quantity': 3,
            'duration': '3 Days',
          },
          {
            'name': 'Chlorpheniramine 4mg (Piriton)',
            'type': 'Tablet',
            'dose': '0+0+1',
            'frequency': 'OD (Bedtime)',
            'instructions': 'At night',
            'quantity': 1,
            'duration': '3 Days',
          },
          {
            'name': 'Syp. Mucaine / Antacid',
            'type': 'Syrup',
            'dose': '2 tsp TDS',
            'frequency': 'TDS (8 Hourly)',
            'instructions': 'Before meals',
            'quantity': 1,
            'duration': '3 Days',
          },
        ],
        'labResults': [
          {'name': 'CBC (Complete Blood Count)'}
        ],
      },
      {
        'id': 'tpl_gastro',
        'name': 'Acute Gastroenteritis',
        'category': 'Gastro',
        'icon': FontAwesomeIcons.bacteria,
        'tone': 'warning',
        'complaint': 'Watery diarrhea, vomiting, and abdominal cramps since morning.',
        'diagnosis': 'Acute Gastroenteritis with mild dehydration',
        'defaultDays': 1,
        'medicines': [
          {
            'name': 'Cap. Ciprofloxacin 500mg',
            'type': 'Capsule',
            'dose': '1+0+1',
            'frequency': 'BD (12 Hourly)',
            'instructions': 'After food',
            'quantity': 2,
            'duration': '3 Days',
          },
          {
            'name': 'Tab. Flagyl 400mg',
            'type': 'Tablet',
            'dose': '1+1+1',
            'frequency': 'TDS (8 Hourly)',
            'instructions': 'With food',
            'quantity': 3,
            'duration': '3 Days',
          },
          {
            'name': 'Syp. ORS Powder / Electrolyte',
            'type': 'Syrup',
            'dose': '1 sachet in 1L water SOS',
            'frequency': 'SOS (As needed)',
            'instructions': 'Drink frequently',
            'quantity': 2,
            'duration': '3 Days',
          },
        ],
        'labResults': [
          {'name': 'Urine R/E'},
          {'name': 'Stool Examination'}
        ],
      },
      {
        'id': 'tpl_tonsillitis',
        'name': 'Acute Tonsillitis',
        'category': 'ENT',
        'icon': FontAwesomeIcons.temperatureHigh,
        'tone': 'info',
        'complaint': 'Severe throat pain, difficulty swallowing, high fever.',
        'diagnosis': 'Acute Follicular Tonsillitis',
        'defaultDays': 1,
        'medicines': [
          {
            'name': 'Tab. Augmentin 625mg',
            'type': 'Tablet',
            'dose': '1+0+1',
            'frequency': 'BD (12 Hourly)',
            'instructions': 'Start of meal',
            'quantity': 2,
            'duration': '5 Days',
          },
          {
            'name': 'Tab. Brufen 400mg',
            'type': 'Tablet',
            'dose': '1+0+1',
            'frequency': 'BD (12 Hourly)',
            'instructions': 'After meals',
            'quantity': 2,
            'duration': '3 Days',
          },
        ],
        'labResults': [],
      },
      {
        'id': 'tpl_hypertension',
        'name': 'Hypertension Review',
        'category': 'Cardio',
        'icon': FontAwesomeIcons.heartPulse,
        'tone': 'muted',
        'complaint': 'Routine monthly follow-up for high blood pressure. Mild morning headache.',
        'diagnosis': 'Essential Hypertension (Stage 1 / Controlled)',
        'defaultDays': 3,
        'medicines': [
          {
            'name': 'Tab. Amlodipine 5mg',
            'type': 'Tablet',
            'dose': '0+1+0',
            'frequency': 'OD (Morning)',
            'instructions': 'Morning before breakfast',
            'quantity': 1,
            'duration': '30 Days',
          },
          {
            'name': 'Tab. Disprin / Lowplat 75mg',
            'type': 'Tablet',
            'dose': '0+0+1',
            'frequency': 'OD (Night)',
            'instructions': 'After dinner',
            'quantity': 1,
            'duration': '30 Days',
          },
        ],
        'labResults': [
          {'name': 'Lipid Profile'},
          {'name': 'RFT (Renal Function Test)'},
          {'name': 'ECG'}
        ],
      },
    ];
  }

  Future<void> _loadDispensaryInventory() async {
    setState(() => _isLoadingInventory = true);
    final List<Map<String, dynamic>> items = [];

    // This PC's stock pool from the stock book (all batches of a medicine added together,
    // other patients' reservations taken off). No made-up stock: an empty pool stays empty.
    try {
      await LocalStorageService.ensureBoxOpen(LocalStorageService.stockBox);
      await LocalStorageService.ensureBoxOpen(LocalStorageService.prescriptionsBox);
      await LocalStorageService.ensureBoxOpen(LocalStorageService.entriesBox);
      final pool = StockPool.current(widget.branchId);
      if (pool != null) {
        // Prescribing view: one "Nebulization" item instead of the Ventolin / saline bottles.
        for (final g in StockReader.groups(pool, forPrescribing: true)) {
          if (g.batches.isEmpty) continue;
          final item = Map<String, dynamic>.from(g.primary);
          final isCustom = item['isCustomized'] == true || item['userEdited'] == true || item['kit'] != null;
          if (!isCustom) {
            final rawName = (item['name'] ?? '').toString();
            item['name'] = MasterProformaService.cleanBrandToFormula(rawName);
          }
          item['quantity'] = g.available.floor();
          items.add(item);
        }
      }
    } catch (e, st) { logQuiet(e, st, 'template_screen#1'); }

    if (mounted) {
      setState(() {
        _inventory = items;
        _isLoadingInventory = false;
      });
    }
  }

  int _getStockForMedicine(String medName) {
    final clean = medName.toLowerCase().trim();
    if (clean.isEmpty) return 0;
    final item = _inventory.firstWhere(
      (m) {
        final name = (m['name'] ?? '').toString().toLowerCase().trim();
        final form = (m['formula'] ?? '').toString().toLowerCase().trim();
        if (name.isEmpty) return false;
        return name.contains(clean) || clean.contains(name) || (form.isNotEmpty && clean.contains(form));
      },
      orElse: () => {},
    );
    // Not in this pool's stock: none available (never an invented figure).
    if (item.isEmpty) return 0;
    final q = item['quantity'] ?? item['stock'] ?? 0;
    return q is num ? q.toInt() : int.tryParse(q.toString()) ?? 0;
  }

  void _applyTemplate(Map<String, dynamic> template) {
    final medsToApply = (template['medicines'] as List<dynamic>?)?.map((e) => Map<String, dynamic>.from(e as Map)).toList() ?? [];
    setState(() {
      _complaintCtrl.text = template['complaint'] ?? '';
      _diagnosisCtrl.text = template['diagnosis'] ?? '';
      _daysOfMedicine = template['defaultDays'] ?? 1;
      _prescriptions = medsToApply;
      _labResults = (template['labResults'] as List<dynamic>?)?.map((e) => Map<String, dynamic>.from(e as Map)).toList() ?? [];
    });
    AppToast.showSnackBar(context, 
      SnackBar(
        content: Text('⚡ Template "${template['name']}" applied!'),
        backgroundColor: _teal,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  void _showSaveAsTemplateDialog() {
    if (_complaintCtrl.text.isEmpty && _diagnosisCtrl.text.isEmpty && _prescriptions.isEmpty) {
      AppToast.showSnackBar(context, 
        SnackBar(content: const Text('Please fill diagnosis or medicines first to save as template!'), backgroundColor: context.comfort.warning),
      );
      return;
    }

    final titleCtrl = TextEditingController(text: _diagnosisCtrl.text.isNotEmpty ? _diagnosisCtrl.text : 'Custom Preset');
    String selectedCategory = 'General';

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDlgState) {
          final c = context.comfort;
          return DoctorDeskDialog(
          icon: Icons.bookmark_add_rounded,
          title: 'Save As Reusable Template',
          content: SizedBox(
            width: 440,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Template Name / Title:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: c.textSecondary)),
                const SizedBox(height: 6),
                TextField(
                  controller: titleCtrl,
                  decoration: InputDecoration(
                    hintText: 'e.g. Typhoid Fever Protocol',
                    filled: true,
                    fillColor: c.surfaceSunken,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
                  ),
                ),
                const SizedBox(height: 14),
                Text('Category:', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: c.textSecondary)),
                const SizedBox(height: 6),
                GmwfSelect<String>(
                  label: 'Category',
                  showLabel: false,
                  value: selectedCategory,
                  expand: true,
                  height: 44,
                  items: [
                    for (final cat in ['General', 'Respiratory', 'Gastro', 'Cardio', 'Pediatric', 'ENT', 'Ortho'])
                      GmwfSelectItem(cat, cat),
                  ],
                  onChanged: (v) => setDlgState(() => selectedCategory = v),
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.all(10),
                  decoration: BoxDecoration(
                    color: _tealLight,
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'Includes: ${_prescriptions.length} Medicine(s) • ${_labResults.length} Lab Test(s) • Day: $_daysOfMedicine',
                    style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: _teal),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: c.brand, foregroundColor: c.onBrand),
              onPressed: () {
                final newTpl = {
                  'id': 'tpl_${DateTime.now().millisecondsSinceEpoch}',
                  'name': titleCtrl.text.trim(),
                  'category': selectedCategory,
                  'icon': Icons.medical_services,
                  'tone': 'brand',
                  'complaint': _complaintCtrl.text.trim(),
                  'diagnosis': _diagnosisCtrl.text.trim(),
                  'defaultDays': _daysOfMedicine,
                  'medicines': List<Map<String, dynamic>>.from(_prescriptions),
                  'labResults': List<Map<String, dynamic>>.from(_labResults),
                };

                setState(() {
                  _templates.insert(0, newTpl);
                });
                Navigator.pop(ctx);
                AppToast.showSnackBar(context, 
                  SnackBar(content: Text('⭐ Saved "${newTpl['name']}" template!'), backgroundColor: _teal),
                );
              },
              child: const Text('Save Template'),
            ),
          ],
        );
        },
      ),
    ).whenComplete(() => disposeAfterClose([titleCtrl]));
  }

  void _clearForm() {
    setState(() {
      _complaintCtrl.clear();
      _diagnosisCtrl.clear();
      _prescriptions.clear();
      _labResults.clear();
      _daysOfMedicine = 1;
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.comfort;
    return Scaffold(
      backgroundColor: c.background,
      appBar: AppBar(
        backgroundColor: c.brand,
        foregroundColor: c.onBrand,
        elevation: 2,
        title: Row(
          children: [
            Icon(Icons.bookmarks_rounded, color: c.onBrand, size: 22),
            const SizedBox(width: 8),
            const Text(
              'Doctor Prescription Templates',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
            ),
          ],
        ),
        actions: [
          TextButton.icon(
            onPressed: _clearForm,
            icon: Icon(Icons.refresh, color: c.onBrand, size: 16),
            label: Text('Reset Form', style: TextStyle(color: c.onBrand, fontSize: 12)),
          ),
          const SizedBox(width: 8),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // ── Templates Quick Bar ──
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [c.brandSoft, c.surfaceSunken],
                  begin: AlignmentDirectional.topStart,
                  end: AlignmentDirectional.bottomEnd,
                ),
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: c.brand.withValues(alpha: 0.35)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(Icons.bolt, color: c.warning, size: 20),
                      const SizedBox(width: 6),
                      Text(
                        'Disease Presets & Prescription Templates',
                        style: TextStyle(fontWeight: FontWeight.bold, fontSize: 14, color: _teal),
                      ),
                      const Spacer(),
                      TextButton.icon(
                        onPressed: _showSaveAsTemplateDialog,
                        icon: Icon(Icons.bookmark_add, size: 15, color: _teal),
                        label: Text('Save Current as Template', style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: _teal)),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _templates.map((tpl) {
                      return ActionChip(
                        avatar: Icon(tpl['icon'] as IconData? ?? Icons.medical_services, size: 14, color: c.onBrand),
                        label: Text(tpl['name'], style: TextStyle(color: c.onBrand, fontSize: 12, fontWeight: FontWeight.w600)),
                        backgroundColor: _toneColor(c, tpl['tone']),
                        elevation: 2,
                        pressElevation: 4,
                        onPressed: () => _applyTemplate(tpl),
                      );
                    }).toList(),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 18),

            // Complaint
            Text('Patient Condition / Complaints', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5, color: _teal)),
            const SizedBox(height: 6),
            TextField(
              controller: _complaintCtrl,
              maxLines: 2,
              decoration: InputDecoration(
                hintText: 'e.g. High grade fever, vomiting...',
                filled: true,
                fillColor: c.surfaceSunken,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
            const SizedBox(height: 14),

            // Diagnosis
            Text('Diagnosis', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5, color: _teal)),
            const SizedBox(height: 6),
            TextField(
              controller: _diagnosisCtrl,
              maxLines: 2,
              decoration: InputDecoration(
                hintText: 'e.g. Acute Viral Gastroenteritis',
                filled: true,
                fillColor: c.surfaceSunken,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
              ),
            ),
            const SizedBox(height: 16),

            // Prescribed Medicines
            Row(
              children: [
                FaIcon(FontAwesomeIcons.pills, color: _teal, size: 16),
                const SizedBox(width: 8),
                Text('Prescribed Medicines (${_prescriptions.length})',
                    style: TextStyle(fontWeight: FontWeight.bold, fontSize: 13.5, color: _teal)),
                const Spacer(),
                if (_prescriptions.isNotEmpty)
                  TextButton(
                    onPressed: () => setState(() => _prescriptions.clear()),
                    child: Text('Clear All', style: TextStyle(color: c.danger, fontSize: 11)),
                  ),
              ],
            ),
            const SizedBox(height: 8),
            if (_prescriptions.isEmpty)
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(24),
                decoration: BoxDecoration(
                  color: c.surfaceSunken,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: c.border),
                ),
                child: Center(
                  child: Text(
                    '⚡ Click any Template above to auto-fill prescription medicines and diagnosis',
                    style: TextStyle(color: c.textSecondary, fontSize: 13),
                  ),
                ),
              )
            else
              ..._prescriptions.map((m) {
                final stock = _getStockForMedicine((m['name'] ?? '').toString());
                final isOutOfStock = stock <= 0;
                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: (isOutOfStock ? c.surfaceSunken : c.surface),
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: (isOutOfStock ? c.danger.withValues(alpha: 0.4) : c.border)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: _tealLight,
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: FaIcon(FontAwesomeIcons.capsules, color: _teal, size: 16),
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    (m['name'] ?? '').toString(),
                                    style: TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13.5,
                                      color: isOutOfStock ? c.textSecondary : null,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 6),
                                // Stock of this dispensary: out-of-stock lines are flagged,
                                // they are never given an invented quantity.
                                Container(
                                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1.5),
                                  decoration: BoxDecoration(
                                    color: (isOutOfStock ? c.dangerBg : c.successBg),
                                    borderRadius: BorderRadius.circular(6),
                                  ),
                                  child: Text(
                                    isOutOfStock ? 'Out of stock' : 'Stock: $stock',
                                    style: TextStyle(
                                      fontSize: 10.5,
                                      fontWeight: FontWeight.bold,
                                      color: (isOutOfStock ? c.danger : c.success),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 2),
                            Text(
                              'Dose: ${m['dose']} • Freq: ${m['frequency']} • Duration: ${m['duration']} • ${m['instructions']}',
                              style: TextStyle(fontSize: 11.5, color: c.textSecondary),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: Icon(Icons.delete_outline, color: c.danger, size: 18),
                        onPressed: () => setState(() => _prescriptions.remove(m)),
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}

import 'package:flutter/material.dart';

import '../../../screens/assessment_history_screen.dart';
import '../../services/web_assessment_service.dart';
import '../../web_theme.dart';
import '../../widgets/web_admin_widgets.dart';
import '../../widgets/web_page_header.dart';

/// Riwayat asesmen web: gabungan screening (PHQ-9 + GAD-7) dan therapy
/// submission (DASS-21 / WHO-5), dengan filter instrumen dan panel Ringkasan Hasil.
class WebAssessmentHistoryView extends StatefulWidget {
  const WebAssessmentHistoryView({
    super.key,
    required this.entries,
    required this.loading,
    required this.onRefresh,
    required this.onBack,
    this.error,
  });

  final List<WebAssessmentHistoryEntry> entries;
  final bool loading;
  final Object? error;
  final VoidCallback onRefresh;
  final VoidCallback onBack;

  @override
  State<WebAssessmentHistoryView> createState() =>
      _WebAssessmentHistoryViewState();
}

class _WebAssessmentHistoryViewState extends State<WebAssessmentHistoryView> {
  /// `null` = semua instrumen.
  WebAssessmentInstrument? _filter;

  List<WebAssessmentHistoryEntry> get _filtered {
    final filter = _filter;
    if (filter == null) return widget.entries;
    return widget.entries
        .where((WebAssessmentHistoryEntry entry) => entry.instrument == filter)
        .toList(growable: false);
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        WebPageHeader(
          title: 'Riwayat asesmen',
          subtitle: 'Semua hasil asesmen Anda dalam WIB, terbaru di atas.',
          trailing: Wrap(
            spacing: 8,
            children: <Widget>[
              OutlinedButton.icon(
                onPressed: widget.loading ? null : widget.onRefresh,
                icon: const Icon(Icons.refresh_rounded, size: 17),
                label: const Text('Muat ulang'),
              ),
              TextButton(
                key: const Key('web-history-back'),
                onPressed: widget.onBack,
                child: const Text('Kembali'),
              ),
            ],
          ),
        ),
        const SizedBox(height: WebSpacing.section),
        Wrap(
          spacing: 12,
          runSpacing: 12,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: <Widget>[
            SizedBox(
              width: 220,
              child: InputDecorator(
                decoration: const InputDecoration(
                  labelText: 'Instrumen',
                  isDense: true,
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<WebAssessmentInstrument?>(
                    key: const Key('web-history-filter'),
                    value: _filter,
                    isExpanded: true,
                    isDense: true,
                    items: const <DropdownMenuItem<WebAssessmentInstrument?>>[
                      DropdownMenuItem<WebAssessmentInstrument?>(
                        value: null,
                        child: Text('Semua instrumen'),
                      ),
                      DropdownMenuItem<WebAssessmentInstrument?>(
                        value: WebAssessmentInstrument.screening,
                        child: Text('PHQ-9 + GAD-7'),
                      ),
                      DropdownMenuItem<WebAssessmentInstrument?>(
                        value: WebAssessmentInstrument.dass21,
                        child: Text('DASS-21'),
                      ),
                      DropdownMenuItem<WebAssessmentInstrument?>(
                        value: WebAssessmentInstrument.who5,
                        child: Text('WHO-5'),
                      ),
                    ],
                    onChanged: (WebAssessmentInstrument? value) =>
                        setState(() => _filter = value),
                  ),
                ),
              ),
            ),
            Text(
              '${_filtered.length} hasil',
              style: const TextStyle(fontSize: 12, color: Color(0xFF6B6377)),
            ),
          ],
        ),
        const SizedBox(height: 14),
        Align(
          alignment: Alignment.centerLeft,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: _buildBody(),
          ),
        ),
      ],
    );
  }

  Widget _buildBody() {
    if (widget.loading) {
      return const WebAdminLoading(label: 'Memuat riwayat...');
    }
    if (widget.error != null) {
      return WebAdminError(error: widget.error!, onRetry: widget.onRefresh);
    }
    final entries = _filtered;
    if (entries.isEmpty) {
      return const WebAdminCard(
        child: Text('Belum ada hasil asesmen pada filter ini.'),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final entry in entries) ...[
          AssessmentHistoryCard(
            key: Key('history-row-${entry.id}'),
            entry: entry.record,
            onTap: () => showAssessmentHistoryDetail(context, entry.record),
          ),
          const SizedBox(height: 12),
        ],
      ],
    );
  }
}

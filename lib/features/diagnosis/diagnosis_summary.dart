import 'dsm5tr_service.dart';

String diagnosisSummaryFor(Iterable<ClinicalDiagnosis> diagnoses) =>
    diagnoses.map((item) => item.summaryEntry).join('\n');

List<ClinicalDiagnosis> selectedDiagnosesFrom(
    String summary, List<ClinicalDiagnosis> catalog) {
  if (summary.trim().isEmpty) return const [];
  final entries = {for (final item in catalog) item.summaryEntry: item};
  final coded = RegExp(r'^([A-Z]\d[0-9A-Z](?:\.[0-9A-Z]{1,4})?) - (.+)$');
  return summary.split('\n').map((line) {
    final match = coded.firstMatch(line.trim());
    final code = match?.group(1) ?? '';
    return entries[line] ??
        ClinicalDiagnosis(
          code: code,
          codeClean: code.replaceAll('.', ''),
          title: match?.group(2) ?? line,
          keywords: const [],
          type: 'previous',
          previousEntry: line,
        );
  }).toList();
}

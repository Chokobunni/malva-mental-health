import 'package:flutter_test/flutter_test.dart';
import 'package:malva_mental_health/features/diagnosis/diagnosis_summary.dart';
import 'package:malva_mental_health/features/diagnosis/dsm5tr_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('searches DSM-5-TR by Indonesian, English and ICD-10-CM code', () async {
    final service = Dsm5trService();
    final gad = (await service.search('kecemasan menyeluruh')).first;
    expect(gad.code, 'F41.1');
    expect((await service.search('F411')).first.title, gad.title);
    expect((await service.search('GAD')).first.title, gad.title);
    final grief = await service.search('prolonged grief');
    expect(grief.single.code, 'F43.81');
    expect(
        grief.single.toJson()['system'], 'http://hl7.org/fhir/sid/icd-10-cm');
    expect(await service.search('X60'), isEmpty);
    expect(await service.search('unknown diagnosis words'), isEmpty);
    expect(await service.search('F'), hasLength(25));
    expect(await service.search(''), hasLength(25));
  });

  test('keeps previous coded and free-text entries when adding a diagnosis',
      () async {
    final service = Dsm5trService();
    final catalog = await service.load();
    const previous = 'F43.8 - Older title\nCatatan lama';
    final restored = selectedDiagnosesFrom(previous, catalog);
    expect(diagnosisSummaryFor(restored), previous);
    final grief = (await service.search('F43.81')).first;
    expect(diagnosisSummaryFor([...restored, grief]),
        '$previous\nF43.81 - ${grief.title}');
  });
}

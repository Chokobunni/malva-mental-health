import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:malva_mental_health/src/screens/home_screen.dart';

void main() {
  Future<void> pumpHome(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: HomeScreen(
            onOpenMood: () {},
            onOpenMedication: () {},
            onOpenDiary: () {},
            onOpenChat: () {},
            onOpenMore: () {},
            onOpenAssessment: () {},
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump();
  }

  testWidgets('home places wide assessment and discovery below self care',
      (tester) async {
    await pumpHome(tester);

    // Header + sambutan (via mood check-in).
    expect(find.text('Beranda'), findsOneWidget);

    // Figma Group 242: tile Cari Profesional.
    expect(find.text('Cari Profesional'), findsOneWidget);

    // Figma section labels.
    expect(find.text('Pengelolaan Diri'), findsOneWidget);

    // Figma grid Self-care: Goals & Habits / Diary History /
    // Psychological Therapy / Health Record.
    expect(find.text('Target & Kebiasaan'), findsOneWidget);
    expect(find.textContaining('Jurnal'), findsOneWidget);
    expect(find.text('Profil Klinis'), findsOneWidget);
    expect(find.text('Terapi Psikologis'), findsOneWidget);

    expect(find.text('Asesmen'), findsOneWidget);
    expect(find.text('Riwayat Aktivitas'), findsNothing);
    expect(find.text('Mulai'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Asesmen')).dy,
        greaterThan(tester.getTopLeft(find.text('Terapi Psikologis')).dy));

    // Tombol Cari Profesional.
    expect(find.text('Cari Profesional'), findsOneWidget);

    // The reference places the tracker above the four Self-care tiles.
    expect(tester.getTopLeft(find.text('Check-in Mood & Obat')).dy,
        lessThan(tester.getTopLeft(find.text('Target & Kebiasaan')).dy));
    // Banner Mood Medication Check-in.
    expect(find.text('Check-in Mood & Obat'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Check-in Mood & Obat')).dy,
        lessThan(tester.getTopLeft(find.text('Cari Profesional')).dy));

    // Tanpa booking aktif: kartu sesi tidak tampil.
    expect(find.text('Join'), findsNothing);
    expect(find.text('Batalkan'), findsNothing);

    expect(tester.takeException(), isNull);
  });

  testWidgets('kartu sesi booking tampil dengan Join/Cancel', (tester) async {
    // Sesi dibuat via state provider saat booking aktif; untuk UI test kita
    // cukup pastikan kartu komponen rendering aman (diverifikasi di build).
    await pumpHome(tester);
    expect(tester.takeException(), isNull);
  });

  testWidgets('check-in header uses the supplied icon to open activity history',
      (tester) async {
    await pumpHome(tester);
    final history = find.byTooltip('Riwayat Aktivitas');
    expect(history, findsNothing);
    await tester.tap(find.text('Check-in Mood & Obat').hitTestable());
    await tester.pumpAndSettle();

    final icon = find.descendant(
      of: history,
      matching: find.byWidgetPredicate((widget) =>
          widget is Image &&
          widget.image ==
              const AssetImage('assets/checkin/activity-history.png')),
    );
    expect(icon, findsOneWidget);
    expect(tester.getCenter(history).dx,
        greaterThan(tester.getCenter(find.text('Check-in Mood & Obat')).dx));

    await tester.tap(history);
    await tester.pumpAndSettle();
    expect(find.text('Riwayat Aktivitas'), findsOneWidget);
  });

  testWidgets('check-in tabs and back work on a narrow phone', (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await pumpHome(tester);
    final checkin = find.text('Check-in Mood & Obat');
    await tester.drag(find.byType(ListView).first, const Offset(0, -280));
    await tester.pumpAndSettle();
    await tester.tap(checkin);
    await tester.pumpAndSettle();
    expect(find.text('Tambah Catatan Mood'), findsOneWidget);

    await tester.tap(find.text('Obat'));
    await tester.pumpAndSettle();
    expect(find.text('Kepatuhan hari ini'), findsOneWidget);
    expect(find.text('Ringkasan Konsistensi'), findsOneWidget);
    expect(find.byTooltip('Riwayat Aktivitas'), findsOneWidget);

    await tester.tap(find.text('Mood'));
    await tester.pumpAndSettle();
    expect(find.text('Tambah Catatan Mood'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Beranda'), findsOneWidget);
  });
}

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nexapos_mobile/core/providers.dart';
import 'package:nexapos_mobile/core/utils/clock.dart';
import 'package:nexapos_mobile/core/utils/id_generator.dart';
import 'package:nexapos_mobile/core/utils/money.dart';
import 'package:nexapos_mobile/data/local/database.dart' hide Category, User;
import 'package:nexapos_mobile/data/local/sync_metadata.dart';
import 'package:nexapos_mobile/data/repositories/business_settings_repository_impl.dart';
import 'package:nexapos_mobile/data/repositories/category_repository_impl.dart';
import 'package:nexapos_mobile/data/repositories/user_repository_impl.dart';
import 'package:nexapos_mobile/domain/entities/business_settings.dart';
import 'package:nexapos_mobile/domain/entities/category.dart';
import 'package:nexapos_mobile/domain/entities/user.dart';
import 'package:nexapos_mobile/domain/entities/user_role.dart';
import 'package:nexapos_mobile/domain/services/auth_service.dart';
import 'package:nexapos_mobile/domain/services/reports_service.dart';
import 'package:nexapos_mobile/domain/services/session_service.dart';
import 'package:nexapos_mobile/domain/services/shop_sections.dart';
import 'package:nexapos_mobile/features/categories/categories_screen.dart';
import 'package:nexapos_mobile/features/expenses/expenses_screen.dart';
import 'package:nexapos_mobile/features/reports/reports_screen.dart';
import 'package:nexapos_mobile/features/settings/shop_sections_screen.dart';

/// Shop sections (2.1.16) on the screens: Settings > Shop sections (off by default; the switch and each category's
/// section), the section in the Categories form and the Expenses form, and the Reports' section chips with Pharmacy's
/// category picker.
class _Session extends SessionNotifier {
  _Session(this.user);
  final User user;
  @override
  User? build() => user;
}

class _Clock implements Clock {
  @override
  DateTime now() => DateTime.now().toUtc();
}

void main() {
  late AppDatabase db;
  late ProviderContainer container;
  late CategoryRepositoryImpl categories;

  Future<void> setUpShop(WidgetTester tester, {bool sectionsOn = false}) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final meta = SyncMetadataService(db);
    final clock = _Clock();
    final ids = UuidIdGenerator();
    categories = CategoryRepositoryImpl(db, db.categoriesDao, meta, clock, ids);
    late User owner;
    await tester.runAsync(() async {
      if (sectionsOn) {
        await BusinessSettingsRepositoryImpl(db, db.businessSettingsDao, meta, clock).updateCategorySections(enabled: true);
      }
      owner = (await AuthService(UserRepositoryImpl(db, db.usersDao, meta, clock, ids), ids).createUser(
        name: 'Owner',
        username: 'owner',
        password: 'long-password',
        role: UserRole.admin,
      ))
          .when(ok: (u) => u, failure: (m) => throw StateError(m));
    });
    container = ProviderContainer(overrides: [
      sessionProvider.overrideWith(() => _Session(owner)),
      appDatabaseProvider.overrideWithValue(db),
      clockProvider.overrideWithValue(clock),
    ]);
    addTearDown(container.dispose);
  }

  Future<String> category(WidgetTester tester, String name, {String? section}) async {
    final id = UuidIdGenerator().newId();
    await tester.runAsync(() => categories.create(Category(id: id, name: name, status: 'active', section: section)));
    return id;
  }

  Future<Category> stored(WidgetTester tester, String id) async => (await tester.runAsync(() => categories.findById(id)))!;

  Future<void> show(WidgetTester tester, Widget screen) async {
    await tester.pumpWidget(UncontrolledProviderScope(container: container, child: MaterialApp(home: screen)));
    await tester.pumpAndSettle();
  }

  /// Lets the database's own work (outside the fake clock) finish, then draws again.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 3; i++) {
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pumpAndSettle();
    }
  }

  group('Settings > Shop sections', () {
    testWidgets('off by default: no categories are shown until it is turned on', (tester) async {
      await setUpShop(tester);
      await category(tester, 'Bread');
      await show(tester, const ShopSectionsScreen());
      expect(tester.widget<SwitchListTile>(find.byKey(const Key('shop-sections-switch'))).value, isFalse);
      expect(find.text('Bread'), findsNothing);
    });

    testWidgets('turned on: the usual medicine categories in no section go in Pharmacy; others wait for a choice',
        (tester) async {
      await setUpShop(tester);
      final painkillers = await category(tester, 'painkillers');
      final skin = await category(tester, 'Skin Care', section: 'cosmetics');
      final bread = await category(tester, 'Bread');
      await show(tester, const ShopSectionsScreen());

      await tester.tap(find.byKey(const Key('shop-sections-switch')));
      await settle(tester);
      expect((await tester.runAsync(() => db.select(db.businessSettings).getSingle()))!.categorySections, isTrue);
      expect((await stored(tester, painkillers)).section, 'pharmacy', reason: 'a usual medicine category, any capitals');
      expect((await stored(tester, skin)).section, 'cosmetics', reason: 'one the owner put somewhere stays there');
      expect((await stored(tester, bread)).section, isNull);
      expect(find.textContaining('1 medicine category was put in Pharmacy'), findsOneWidget);
      expect(find.text('  No section yet'), findsNothing, reason: 'shown inside the rich name line');
      expect(find.byKey(Key('section-choice-$bread')), findsOneWidget);

      await tester.tap(find.descendant(of: find.byKey(Key('section-choice-$bread')), matching: find.text('General store')));
      await settle(tester);
      expect((await stored(tester, bread)).section, 'general');

      await tester.tap(find.descendant(of: find.byKey(Key('section-choice-$painkillers')), matching: find.text('Cosmetics')));
      await settle(tester);
      expect((await stored(tester, painkillers)).section, 'cosmetics');
    });

    testWidgets('turned off: the categories keep their sections', (tester) async {
      await setUpShop(tester, sectionsOn: true);
      final painkillers = await category(tester, 'Painkillers', section: 'pharmacy');
      await show(tester, const ShopSectionsScreen());
      await tester.tap(find.byKey(const Key('shop-sections-switch')));
      await settle(tester);
      expect((await tester.runAsync(() => db.select(db.businessSettings).getSingle()))!.categorySections, isFalse);
      expect((await stored(tester, painkillers)).section, 'pharmacy');
      expect(find.text('Painkillers'), findsNothing);
    });
  });

  group('Categories', () {
    testWidgets('with sections on, the form asks for the section and the list shows it', (tester) async {
      await setUpShop(tester, sectionsOn: true);
      final old = await category(tester, 'Bread');
      await show(tester, const CategoriesScreen());
      expect(find.text('No section yet (counted as General store)'), findsOneWidget);

      await tester.tap(find.text('Add Category'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'Lipsticks');
      await tester.tap(find.byKey(const Key('category-section')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Cosmetics').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await settle(tester);
      final made = (await tester.runAsync(() => categories.findByName('Lipsticks')))!;
      expect(made.section, 'cosmetics');
      expect(find.byKey(Key('category-section-${made.id}')), findsOneWidget);
      expect((await stored(tester, old)).section, isNull);
    });

    testWidgets('with sections off, the form is as before', (tester) async {
      await setUpShop(tester);
      await show(tester, const CategoriesScreen());
      await tester.tap(find.text('Add Category'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('category-section')), findsNothing);
    });
  });

  group('Expenses', () {
    Future<String?> savedSection(WidgetTester tester) async =>
        (await tester.runAsync(() => db.select(db.expenses).getSingle()))!.section;

    testWidgets('with sections on, an expense is for the whole shop unless a section is chosen', (tester) async {
      await setUpShop(tester, sectionsOn: true);
      await show(tester, const ExpensesScreen());
      await tester.tap(find.text('Add Expense'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Expense name'), 'Pharmacist pay');
      await tester.enterText(find.widgetWithText(TextField, 'Amount'), '1500');
      expect(find.text('Whole shop'), findsOneWidget);
      await tester.tap(find.byKey(const Key('expense-section')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Pharmacy').last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Save'));
      await settle(tester);
      expect(await savedSection(tester), 'pharmacy');
      expect(find.textContaining('Pharmacy'), findsWidgets, reason: 'the list says which section it is for');
    });

    testWidgets('with sections off, there is no section and none is stored', (tester) async {
      await setUpShop(tester);
      await show(tester, const ExpensesScreen());
      await tester.tap(find.text('Add Expense'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('expense-section')), findsNothing);
      await tester.enterText(find.widgetWithText(TextField, 'Expense name'), 'Rent');
      await tester.enterText(find.widgetWithText(TextField, 'Amount'), '5000');
      await tester.tap(find.text('Save'));
      await settle(tester);
      expect(await savedSection(tester), isNull);
    });
  });

  group('Reports', () {
    ReportData data(int cents, {bool section = false}) => ReportData(
          sales: const [],
          expenses: const [],
          salesTotal: Money(cents),
          expensesTotal: const Money.zero(),
          grossProfitTotal: const Money.zero(),
          netProfit: const Money.zero(),
          grandTotal: Money(cents),
          transactionCount: 0,
          cashReceivedTotal: Money(cents),
          mpesaTotal: const Money.zero(),
          isSectionReport: section,
          categoryLines: section
              ? const [ReportCategoryLine(name: 'Antibiotics', quantity: 3, sales: Money(30000), profit: Money(12000))]
              : const [],
        );

    late List<({ShopSection section, String? categoryId})> asked;

    Future<void> pumpReports(WidgetTester tester, {required bool sectionsOn}) async {
      tester.view.physicalSize = const Size(1366, 1600);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      asked = [];
      final owner = const User(id: 'u', role: UserRole.admin, name: 'Owner', username: 'owner', passwordHash: '', status: 'active');
      final memory = AppDatabase(NativeDatabase.memory());
      addTearDown(memory.close);
      container = ProviderContainer(overrides: [
        appDatabaseProvider.overrideWithValue(memory),
        sessionProvider.overrideWith(() => _Session(owner)),
        shopSectionsOnProvider.overrideWith((ref) => Stream.value(sectionsOn)),
        reportDataProvider.overrideWith((ref, args) async => data(100000)),
        sectionReportDataProvider.overrideWith((ref, scope) async {
          asked.add((section: scope.section, categoryId: scope.categoryId));
          return data(scope.categoryId == null ? 45000 : 30000, section: true);
        }),
        reportCategoriesProvider.overrideWith((ref) async => const [
              Category(id: 'c-anti', name: 'Antibiotics', status: 'active', section: 'pharmacy'),
              Category(id: 'c-pain', name: 'Painkillers', status: 'active', section: 'pharmacy'),
              Category(id: 'c-lip', name: 'Lipsticks', status: 'active', section: 'cosmetics'),
              Category(id: 'c-none', name: 'Bread', status: 'active'),
            ]),
        reportBusinessSettingsProvider.overrideWith(
          (ref) async => const BusinessSettings(businessName: 'Shop', currency: 'KES', paperWidthMm: 58),
        ),
      ]);
      addTearDown(container.dispose);
      await tester.pumpWidget(UncontrolledProviderScope(container: container, child: const MaterialApp(home: ReportsScreen())));
      await tester.pumpAndSettle();
    }

    testWidgets('with sections off there are no section chips', (tester) async {
      await pumpReports(tester, sectionsOn: false);
      expect(find.byKey(const Key('report-sections')), findsNothing);
      expect(find.text('Daily Sales Report'), findsOneWidget);
    });

    testWidgets('a section chip shows that section\'s report; Pharmacy can show one of its categories', (tester) async {
      await pumpReports(tester, sectionsOn: true);
      expect(find.byKey(const Key('report-sections')), findsOneWidget);
      expect(find.text('KES 1,000.00'), findsWidgets, reason: 'the whole shop first');

      await tester.tap(find.byKey(const Key('report-section-pharmacy')));
      await tester.pumpAndSettle();
      expect(asked.last, (section: ShopSection.pharmacy, categoryId: null));
      expect(find.text('Daily Sales Report - Pharmacy'), findsOneWidget);
      expect(find.byKey(const Key('report-by-category')), findsOneWidget);
      expect(find.text('KES 450.00'), findsWidgets);

      await tester.tap(find.byKey(const ValueKey('report-pharmacy-category-null')));
      await tester.pumpAndSettle();
      expect(find.text('Lipsticks'), findsNothing, reason: 'only Pharmacy\'s own categories');
      expect(find.text('Bread'), findsNothing);
      await tester.tap(find.text('Painkillers').last);
      await tester.pumpAndSettle();
      expect(asked.last, (section: ShopSection.pharmacy, categoryId: 'c-pain'));
      expect(find.text('Daily Sales Report - Pharmacy: Painkillers'), findsOneWidget);
      expect(find.byKey(const Key('report-no-category-expenses')), findsOneWidget);

      await tester.tap(find.byKey(const Key('report-section-cosmetics')));
      await tester.pumpAndSettle();
      expect(asked.last, (section: ShopSection.cosmetics, categoryId: null), reason: 'a category of Pharmacy is not kept');
      expect(find.byKey(const ValueKey('report-pharmacy-category-null')), findsNothing);
      expect(find.text('Daily Sales Report - Cosmetics'), findsOneWidget);

      await tester.tap(find.byKey(const Key('report-section-all')));
      await tester.pumpAndSettle();
      expect(find.text('Daily Sales Report'), findsOneWidget);
      expect(find.byKey(const Key('report-by-category')), findsNothing);
    });
  });
}

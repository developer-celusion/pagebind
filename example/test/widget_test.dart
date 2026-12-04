import 'package:flutter_test/flutter_test.dart';
import 'package:pagebind_example/main.dart';

void main() {
  testWidgets('renders PageBindExampleApp', (WidgetTester tester) async {
    await tester.pumpWidget(const PageBindExampleApp());
    expect(find.text('pagebind Example'), findsOneWidget);
  });
}

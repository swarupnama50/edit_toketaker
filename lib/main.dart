import 'package:material_ui/material_ui.dart';
import 'package:token_taker/fake_radio.dart';
import 'package:token_taker/first_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const MyApp());
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'FM Radio',
      debugShowCheckedModeBanner: false,
      builder: (context, child) => LockGate(child: child!),
      home: const FirstScreen(),
    );
  }
}

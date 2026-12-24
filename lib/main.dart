import 'package:material_ui/material_ui.dart';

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

      home: const FirstScreen(),
    );
  }
}

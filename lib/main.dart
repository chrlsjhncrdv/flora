import 'package:flutter/material.dart';
import 'package:flora/data/model_repository.dart';
import 'package:flora/data/species_repository.dart';
import 'package:flora/screens/splash_screen.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Supabase.initialize(
    url: 'https://ynpmpmjpopkbhbeljfcs.supabase.co',
    anonKey: 'sb_publishable_hYM4hWDvcV30It_P6mTRnw_sSdbpnPJ',
  );

  await SpeciesRepository.instance.initialize();
  await ModelRepository.instance.initialize();

  runApp(const FloraApp());
}

class FloraApp extends StatelessWidget {
  const FloraApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Flora',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF15803D),
      ),

      home: const SplashScreen(),
    );
  }
}
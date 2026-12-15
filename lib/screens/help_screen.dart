import 'package:flutter/material.dart';

class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Справка')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: const [
          _HelpSection(
            title: '1. Принцип работы',
            body:
                'Susanin 40° ведёт по заранее загруженному маршруту (GPX) голосом без отображения карты на экране. '
                'Оффлайн-карта формата .map (OpenAndroMaps) используется как база данных дорожной сети для поиска развилок и оценки качества дорог.',
          ),
          _HelpSection(
            title: '2. Симметричный циферблат поворотов (1..5)',
            body:
                'Направление поворота задаётся по симметричному циферблату с шагом 30° в каждую сторону:\n'
                '• Прямо: от -15° до +15°.\n'
                '• 1 (30°): слегка в сторону («налево 1» / «направо 1»).\n'
                '• 2 (60°): плавный поворот («налево 2» / «направо 2»).\n'
                '• 3 (90°): поворот под прямым углом («налево 3» / «направо 3»).\n'
                '• 4 (120°) и 5 (150°): крутые повороты («налево 4», «направо 5»).\n'
                '• Назад (> 165°): разворот на 180° («назад»).',
          ),
          _HelpSection(
            title: '3. Развилки карты и компактный формат',
            body:
                '• Команды выдаются только на узлах-развилках векторной карты.\n'
                '• Если главная дорога изгибается, а в сторону отходят только дороги худшего класса, программа молчит.\n'
                '• Предупреждения произносятся кратко: «70 налево 3» за 70 м и «налево 3» за 30 м до перекрёстка.',
          ),
          _HelpSection(
            title: '4. Команда «Прямо»',
            body:
                'На равнозначном перекрёстке программа молчит. Команда «прямо» озвучивается только тогда, когда маршрут идёт прямо, а в сторону отходит дорога более высокого класса или с лучшим покрытием.',
          ),
          _HelpSection(
            title: '5. Коридор и запись трека',
            body:
                '• При выходе за пределы коридора (по умолчанию 30 м) программа сообщает сторону и расстояние до маршрута («маршрут слева 40 м») и повторяет напоминание через 1 минуту.\n'
                '• Фактический трек записывается непрерывно с момента нажатия «Старт» до подтверждения выхода. При выходе трек и отладочные метки событий сохраняются в Download/Susanin40/.',
          ),
        ],
      ),
    );
  }
}

class _HelpSection extends StatelessWidget {
  final String title;
  final String body;

  const _HelpSection({required this.title, required this.body});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 18),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            title,
            style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          Text(
            body,
            style: const TextStyle(fontSize: 15, height: 1.4),
          ),
        ],
      ),
    );
  }
}

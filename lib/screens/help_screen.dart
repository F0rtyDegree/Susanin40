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
            title: '2. Конвенция нумерации поворотов (важно)',
            body:
                'Если на одной стороне (слева или справа) отходит два и более пути, повороты нумеруются от направления «НАЗАД» к направлению «ПРЯМО»:\n'
                '• Первый поворот — самый крутой поворот назад (ближе к развороту на 180°).\n'
                '• Второй и последующие — более пологие повороты, расположенные ближе к движению прямо.\n'
                '• Если угол поворота превышает 150°, добавляется слово «резко» (например: «резко налево первый поворот»).',
          ),
          _HelpSection(
            title: '3. Развилки карты и геометрические повороты',
            body:
                '• Нумерованные команды («направо второй поворот», «прямо») выдаются только на узлах, найденных в векторной карте.\n'
                '• Предупреждения без нумерации («налево», «направо») срабатывают на резких изломах (≥ 50°) самого GPX-маршрута, если в радиусе 25 м нет озвучиваемой развилки карты.',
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

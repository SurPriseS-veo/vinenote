import 'package:flutter_test/flutter_test.dart';
import 'package:vine_app/core/utils/image_utils.dart';
import 'package:vine_app/models/vine_item.dart';

void main() {
  group('Optimisation URL images Amazon', () {
    test('Ajoute le suffixe de redimensionnement sur URL standard', () {
      const original = 'https://m.media-amazon.com/images/I/71xyzAB12L.jpg';
      final optimized = getOptimizedAmazonImageUrl(original, size: 160);
      expect(optimized, 'https://m.media-amazon.com/images/I/71xyzAB12L._SL160_.jpg');
    });

    test('Remplace un modificateur existant par la taille demandée', () {
      const original = 'https://m.media-amazon.com/images/I/71xyzAB12L._AC_SL1500_.jpg';
      final optimized = getOptimizedAmazonImageUrl(original, size: 320);
      expect(optimized, 'https://m.media-amazon.com/images/I/71xyzAB12L._SL320_.jpg');
    });

    test('Conserve les URLs non-Amazon sans altération', () {
      const nonAmazon = 'https://example.com/photo.png';
      expect(getOptimizedAmazonImageUrl(nonAmazon, size: 160), nonAmazon);
    });
  });

  group('Optimisation et mise en cache du numericPrice', () {
    test('Calcule et met en cache la valeur numérique', () {
      final item = VineItem(
        id: 'item1',
        asin: 'B00TEST123',
        title: 'Produit test',
        imageUrl: '',
        orderDate: DateTime(2026, 1, 1),
        price: ' 24,99 € ',
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      );

      expect(item.numericPrice, 24.99);
      // Deuxième lecture immédiate depuis la variable finale en cache
      expect(item.numericPrice, 24.99);
    });
  });
}

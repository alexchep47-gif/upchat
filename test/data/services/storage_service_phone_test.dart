import 'package:flutter_test/flutter_test.dart';
import 'package:upchat/data/services/storage_service.dart';

void main() {
  group('StorageService.isValidPhoneNumber', () {
    test('normalizes a local Cameroon number before validating it', () {
      expect(StorageService.isValidPhoneNumber('6 77 15 23 00'), isTrue);
    });

    test('accepts an international E.164 number', () {
      expect(StorageService.isValidPhoneNumber('+1 202-555-0134'), isTrue);
    });

    test('rejects short input and punctuation-only input', () {
      expect(StorageService.isValidPhoneNumber('12345'), isFalse);
      expect(StorageService.isValidPhoneNumber('---'), isFalse);
    });

    test('rejects numbers longer than the E.164 limit', () {
      expect(StorageService.isValidPhoneNumber('+1234567890123456'), isFalse);
    });
  });
}

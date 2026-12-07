import { describe, expect, it } from 'vitest';
import { resolveLocale, SUPPORTED_LOCALES } from './locale';

describe('available app locales', () => {
  it('exposes only locales with shipped message catalogues', () => {
    expect(SUPPORTED_LOCALES).toEqual(['en', 'pt', 'es', 'ko']);
    expect(SUPPORTED_LOCALES).not.toContain('bn');
  });

  it.each(['bn', 'fr', 'unknown', '', undefined, null])(
    'falls back to English for unsupported locale %s',
    (locale) => {
      expect(resolveLocale(locale)).toBe('en');
    }
  );

  it.each(SUPPORTED_LOCALES)('preserves supported locale %s', (locale) => {
    expect(resolveLocale(locale)).toBe(locale);
  });
});

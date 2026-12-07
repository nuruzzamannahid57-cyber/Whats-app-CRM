export const SUPPORTED_LOCALES = ['en', 'pt', 'es', 'ko'] as const;

export type SupportedLocale = (typeof SUPPORTED_LOCALES)[number];

/** Resolve unsupported or not-yet-shipped locales to the English catalogue. */
export function resolveLocale(locale: string | undefined | null): SupportedLocale {
  return (SUPPORTED_LOCALES as readonly string[]).includes(locale ?? '')
    ? (locale as SupportedLocale)
    : 'en';
}

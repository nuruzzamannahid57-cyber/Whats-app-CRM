'use client';

import { useCallback, useEffect, useRef, useState } from 'react';
import { Loader2, Upload } from 'lucide-react';
import { useTranslations } from 'next-intl';
import { toast } from 'sonner';

import { Button } from '@/components/ui/button';
import {
  Card,
  CardContent,
  CardDescription,
  CardHeader,
  CardTitle,
} from '@/components/ui/card';
import { Textarea } from '@/components/ui/textarea';
import type {
  RosterAnalyzeResult,
  RosterApplyResult,
} from '@/lib/carrybee/roster-service';

// The Roster screen: super admin only (the API re-checks server-side).
// Every write is preceded by an explicit dry-run diff — the Apply button
// only arms after a clean analysis, and the server re-validates plus
// matches the confirmed input hash before touching anything.
export function RosterTab() {
  const t = useTranslations('Settings.roster');
  const [csv, setCsv] = useState('');
  const [sheetAvailable, setSheetAvailable] = useState(false);
  const [busy, setBusy] = useState<'idle' | 'analyze' | 'sync' | 'apply'>('idle');
  const [result, setResult] = useState<RosterAnalyzeResult | null>(null);
  const [resultSource, setResultSource] = useState<{ csv: string } | null>(null);
  const [applyArmed, setApplyArmed] = useState(false);
  const fileRef = useRef<HTMLInputElement>(null);

  useEffect(() => {
    let cancelled = false;
    fetch('/api/carrybee/roster')
      .then((res) => res.json())
      .then((payload: { sheetSyncAvailable?: boolean }) => {
        if (!cancelled) setSheetAvailable(Boolean(payload.sheetSyncAvailable));
      })
      .catch(() => undefined);
    return () => {
      cancelled = true;
    };
  }, []);

  const analyze = useCallback(
    async (kind: 'upload' | 'sync') => {
      const body = kind === 'sync' ? { sync: true } : { csv };
      if (kind === 'upload' && !csv.trim()) {
        toast.error(t('uploadHint'));
        return;
      }
      setBusy(kind === 'sync' ? 'sync' : 'analyze');
      setApplyArmed(false);
      try {
        const res = await fetch('/api/carrybee/roster', {
          method: 'POST',
          headers: { 'Content-Type': 'application/json' },
          body: JSON.stringify(body),
        });
        const payload = (await res.json()) as RosterAnalyzeResult & {
          error?: string;
          details?: string[];
        };
        if (!res.ok) {
          const details = Array.isArray(payload.details)
            ? payload.details.join('\n')
            : '';
          toast.error(payload.error ?? t('loadFailed'), {
            description: details || undefined,
          });
          setResult(null);
          setResultSource(null);
          return;
        }
        setResult(payload);
        // Upload applies re-post the exact text that was analyzed; sheet
        // sync re-fetches server-side (the input hash guards against drift).
        setResultSource(kind === 'sync' ? { csv: '' } : { csv });
      } catch {
        toast.error(t('loadFailed'));
      } finally {
        setBusy('idle');
      }
    },
    [csv, t]
  );

  const runApply = useCallback(async () => {
    if (!result || !resultSource) return;
    setBusy('apply');
    try {
      const res = await fetch('/api/carrybee/roster/apply', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify(
          resultSource.csv
            ? { csv: resultSource.csv, inputHash: result.inputHash, confirm: true }
            : { sync: true, inputHash: result.inputHash, confirm: true }
        ),
      });
      const payload = (await res.json()) as RosterApplyResult & { error?: string };
      if (!res.ok) {
        toast.error(payload.error ?? t('applyFailed'), {
          description:
            (payload as { details?: string[] }).details?.join('\n') || undefined,
        });
        if (res.status === 409) {
          // Sheet moved on since the diff — force a fresh dry run.
          setResult(null);
          setResultSource(null);
          setApplyArmed(false);
        }
        return;
      }
      const counts = payload.counts;
      toast.success(t('applied'), {
        description: `${counts.newUsers} new · ${counts.roleChanges} role · ${counts.teamChanges} team · ${counts.newTeams} teams`,
      });
      setResult(null);
      setResultSource(null);
      setApplyArmed(false);
      setCsv('');
    } catch {
      toast.error(t('applyFailed'));
    } finally {
      setBusy('idle');
    }
  }, [result, resultSource, t]);

  const onFile = useCallback(
    async (event: React.ChangeEvent<HTMLInputElement>) => {
      const file = event.target.files?.[0];
      if (!file) return;
      setCsv(await file.text());
      setResult(null);
      setResultSource(null);
      setApplyArmed(false);
    },
    []
  );

  const diff = result?.diff ?? null;
  const hasErrors = (result?.errors.length ?? 0) > 0;
  const canApply = Boolean(result && !hasErrors && diff);

  return (
    <div className="flex flex-col gap-4">
      <Card className="border-border bg-card">
        <CardHeader>
          <CardTitle className="text-foreground">{t('title')}</CardTitle>
          <CardDescription className="text-muted-foreground">
            {t('uploadHint')}
          </CardDescription>
        </CardHeader>
        <CardContent className="flex flex-col gap-3">
          <Textarea
            value={csv}
            onChange={(event) => setCsv(event.target.value)}
            rows={8}
            spellCheck={false}
            placeholder="Team Name,Full Name,Designation,Mail,EPID,Role"
            className="border-border bg-muted text-foreground placeholder:text-muted-foreground font-mono text-xs"
          />
          <div className="flex flex-wrap gap-2">
            <Button
              type="button"
              variant="outline"
              onClick={() => fileRef.current?.click()}
              disabled={busy !== 'idle'}
              className="border-border text-foreground"
            >
              <Upload className="mr-2 size-4" />
              {t('chooseFile')}
            </Button>
            <input
              ref={fileRef}
              type="file"
              accept=".csv,text/csv"
              onChange={onFile}
              className="hidden"
            />
            <Button
              type="button"
              onClick={() => analyze('upload')}
              disabled={busy !== 'idle'}
              className="bg-primary text-primary-foreground hover:bg-primary/90"
            >
              {busy === 'analyze' ? <Loader2 className="mr-2 size-4 animate-spin" /> : null}
              {t('dryRun')}
            </Button>
            <Button
              type="button"
              variant="outline"
              onClick={() => analyze('sync')}
              disabled={busy !== 'idle' || !sheetAvailable}
              title={sheetAvailable ? undefined : t('syncUnavailable')}
              className="border-border text-foreground"
            >
              {busy === 'sync' ? <Loader2 className="mr-2 size-4 animate-spin" /> : null}
              {t('sync')}
            </Button>
            {!sheetAvailable ? (
              <span className="text-muted-foreground self-center text-xs">
                {t('syncUnavailable')}
              </span>
            ) : null}
          </div>
        </CardContent>
      </Card>

      {result ? (
        <Card className="border-border bg-card">
          <CardHeader>
            <CardTitle className="text-foreground">{t('diffTitle')}</CardTitle>
            <CardDescription className="text-muted-foreground">
              {t('diffHint')}
            </CardDescription>
          </CardHeader>
          <CardContent className="flex flex-col gap-3 text-sm">
            {hasErrors ? (
              <div className="rounded-lg border border-red-500/20 bg-red-500/10 px-4 py-3">
                <div className="mb-1 font-medium text-red-400">
                  {t('errorsTitle')}
                </div>
                <ul className="list-disc pl-5 text-red-300">
                  {result.errors.map((issue) => (
                    <li key={issue}>{issue}</li>
                  ))}
                </ul>
              </div>
            ) : null}

            {result.warnings.length > 0 ? (
              <div className="rounded-lg border border-amber-500/20 bg-amber-500/10 px-4 py-3 text-amber-300">
                <div className="mb-1 font-medium">{t('warningsTitle')}</div>
                <ul className="list-disc pl-5">
                  {result.warnings.map((warning) => (
                    <li key={warning}>{warning}</li>
                  ))}
                </ul>
              </div>
            ) : null}

            {diff ? (
              <>
                <DiffList
                  title={`${t('newUsers')} (${diff.newUsers.length})`}
                  empty={t('none')}
                  rows={diff.newUsers.map(
                    (user) => `${user.email} — ${user.role}`
                  )}
                />
                <DiffList
                  title={`${t('roleChanges')} (${diff.roleChanges.length})`}
                  empty={t('none')}
                  rows={diff.roleChanges.map(
                    (change) =>
                      `${change.email} — ${change.current} → ${change.next}`
                  )}
                />
                <DiffList
                  title={`${t('teamChanges')} (${diff.teamChanges.length})`}
                  empty={t('none')}
                  rows={diff.teamChanges.map((change) => {
                    const parts: string[] = [];
                    if (change.added.length)
                      parts.push(`+${change.added.join(', ')}`);
                    if (change.removed.length)
                      parts.push(`−${change.removed.join(', ')}`);
                    return `${change.email} — ${parts.join(' ')}`;
                  })}
                />
                <DiffList
                  title={`${t('newTeams')} (${diff.newTeams.length})`}
                  empty={t('none')}
                  rows={diff.newTeams}
                />
                <DiffList
                  title={`${t('missing')} (${diff.missingFromSheet.length})`}
                  empty={t('none')}
                  rows={diff.missingFromSheet}
                />
                {diff.warnings.length === 0 &&
                diff.newUsers.length === 0 &&
                diff.roleChanges.length === 0 &&
                diff.teamChanges.length === 0 &&
                diff.newTeams.length === 0 ? (
                  <p className="text-muted-foreground">{t('noChanges')}</p>
                ) : null}
              </>
            ) : null}

            {canApply && diff ? (
              <div className="mt-1 flex gap-2">
                <Button
                  type="button"
                  onClick={() => setApplyArmed(true)}
                  disabled={busy !== 'idle'}
                  className="bg-primary text-primary-foreground hover:bg-primary/90"
                >
                  {t('apply')}
                </Button>
                {applyArmed ? (
                  <>
                    <Button
                      type="button"
                      onClick={runApply}
                      disabled={busy !== 'idle'}
                      className="bg-red-600 text-white hover:bg-red-700"
                    >
                      {busy === 'apply' ? (
                        <Loader2 className="mr-2 size-4 animate-spin" />
                      ) : null}
                      {t('confirmApply')}
                    </Button>
                    <Button
                      type="button"
                      variant="outline"
                      onClick={() => setApplyArmed(false)}
                      disabled={busy !== 'idle'}
                      className="border-border text-foreground"
                    >
                      {t('cancel')}
                    </Button>
                  </>
                ) : null}
              </div>
            ) : null}
          </CardContent>
        </Card>
      ) : null}
    </div>
  );
}

function DiffList({
  title,
  rows,
  empty,
}: {
  title: string;
  rows: string[];
  empty: string;
}) {
  if (rows.length === 0) {
    return (
      <div>
        <div className="font-medium text-foreground">{title}</div>
        <div className="text-muted-foreground text-xs">{empty}</div>
      </div>
    );
  }
  return (
    <div>
      <div className="font-medium text-foreground">{title}</div>
      <ul className="text-muted-foreground mt-1 list-disc pl-5 text-xs">
        {rows.map((row) => (
          <li key={row}>{row}</li>
        ))}
      </ul>
    </div>
  );
}

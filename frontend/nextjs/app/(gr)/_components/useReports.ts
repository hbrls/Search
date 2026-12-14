'use client';

import { useEffect, useMemo, useSyncExternalStore } from 'react';
import { reportsStore, summarize } from '@/lib/research/reports';

/** The backend's saved reports, newest first. */
export function useReports() {
  const store = useSyncExternalStore(reportsStore.subscribe, reportsStore.get, reportsStore.get);

  useEffect(() => {
    void reportsStore.refresh();
  }, []);

  const rows = useMemo(
    () => store.reports.filter((r) => r.answer?.trim()).map(summarize).sort((a, b) => b.timestamp - a.timestamp),
    [store.reports],
  );
  return { rows, status: store.status };
}

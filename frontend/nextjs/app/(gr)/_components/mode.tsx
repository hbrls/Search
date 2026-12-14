'use client';

/** Routes shared by the app navigation. */
export function useLinks() {
  return {
    home: '/',
    archive: '/archive',
    report: (id: string) => `/research/${id}`,
  };
}

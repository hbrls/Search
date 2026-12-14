'use client';

import dynamic from 'next/dynamic';
import { usePathname } from 'next/navigation';
import { useEffect, useState } from 'react';

const ResearchScreen = dynamic(() => import('./ResearchScreen'), { ssr: false });

export default function ResearchPage() {
  const pathname = usePathname();
  const [mounted, setMounted] = useState(false);

  useEffect(() => setMounted(true), []);

  if (!mounted) return null;

  const match = /^\/research\/([^/]+)\/?$/.exec(pathname);
  if (!match) return null;

  const id = decodeURIComponent(match[1]);
  return <ResearchScreen key={id} id={id} />;
}

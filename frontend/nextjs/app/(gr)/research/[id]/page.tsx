import ResearchPage from './ResearchPage';

export function generateStaticParams() {
  return [{ id: 'placeholder' }];
}

export default function Page() {
  return <ResearchPage />;
}

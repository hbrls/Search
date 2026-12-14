/** The browser talks directly to this backend, independently of the frontend's origin. */
export const getHost = (): string => {
  const backendUrl = process.env.NEXT_PUBLIC_GPTR_API_URL?.trim();
  if (!backendUrl) {
    throw new Error('NEXT_PUBLIC_GPTR_API_URL must be set to the public backend URL.');
  }

  let url: URL;
  try {
    url = new URL(backendUrl);
  } catch {
    throw new Error('NEXT_PUBLIC_GPTR_API_URL must be an absolute HTTP(S) URL.');
  }
  if (!/^https?:\/\//i.test(backendUrl) || !['http:', 'https:'].includes(url.protocol) || url.search || url.hash || url.username || url.password) {
    throw new Error('NEXT_PUBLIC_GPTR_API_URL must be an HTTP(S) base URL without credentials, query or fragment.');
  }

  return url.toString().replace(/\/+$/, '');
};

export const getBackendUrl = (path: string): string =>
  new URL(path.replace(/^\/+/, ''), `${getHost()}/`).href;

export const getWebSocketUrl = (): string =>
  getBackendUrl('/ws').replace(/^http/, 'ws');

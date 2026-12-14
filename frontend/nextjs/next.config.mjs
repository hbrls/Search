import withPWAInit from "@ducanh2912/next-pwa";
import { PHASE_DEVELOPMENT_SERVER } from "next/constants.js";

/** @type {import('next').NextConfig} */
const nextConfig = {
  images: {
    remotePatterns: [
      {
        hostname: 'www.google.com',
      },
      {
        hostname: 'localhost',
      }
    ],
  },
};

const withPWA = withPWAInit({
  dest: "public",
  register: true,
  skipWaiting: true,
  disable: process.env.NODE_ENV === "development",
});

export default (phase) => withPWA({
  ...nextConfig,
  ...(phase !== PHASE_DEVELOPMENT_SERVER && {
    output: 'export',
    images: { ...nextConfig.images, unoptimized: true },
  }),
});

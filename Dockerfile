FROM node:24-alpine

WORKDIR /app

# Install pnpm
RUN corepack enable pnpm

# Copy package files
COPY package.json pnpm-lock.yaml ./

# Install dependencies
RUN pnpm install --verify-peer-dependencies=false

# Copy source code
COPY . .

# Build backend (dist files are also committed, but rebuild to be safe)
RUN tsc -p packages/dhira-brand/tsconfig.json && \
    tsc -p packages/dhira-cordis/tsconfig.json && \
    tsc -p packages/dhira-error/tsconfig.json && \
    tsc -p packages/dhira-shared/tsconfig.json && \
    tsc -p packages/dhira-worker-registry/tsconfig.json && \
    tsc -p packages/dhira-health-monitor/tsconfig.json && \
    tsc -p packages/dhira-codespace-manager/tsconfig.json && \
    tsc -p packages/dhira-traffic-router/tsconfig.json && \
    tsc -p packages/dhira-tigris-storage/tsconfig.json && \
    tsc -p apps/dhira-backend/tsconfig.json

# Expose port (Render sets PORT env var)
EXPOSE 8001

# Start the backend
CMD ["node", "apps/dhira-backend/dist/index.js"]

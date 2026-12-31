# 應用程式後端（決策紀錄第 15 條）。compose 服務，只在內部網路，經 nginx 的 /api/ 對外。
# 建置：node:22-alpine 編譯 TypeScript；執行：只裝 production 相依（@node-rs/argon2 有 musl 預編譯版，不需編譯工具）
# vendor/：個人套件庫的打包檔（package.json 以 file: 引用），npm ci 之前要先複製
FROM node:22-alpine AS build
WORKDIR /app
COPY package.json package-lock.json ./
COPY vendor ./vendor
RUN npm ci --no-audit --no-fund
COPY tsconfig.json ./
COPY src ./src
RUN npm run build

FROM node:22-alpine
# 讀入向量檔（決策紀錄第 17 條 2026-10-20 補充）：GDAL 的 ogrinfo、ogr2ogr（DGN V7、DXF、KML、Shapefile、GeoJSON；約 36 MB）
# 2026-10-25 探測：Alpine 3.24、GDAL 3.13.3；KMZ 用 /vsizip/ 開（直接開要 LIBKML 外掛，不裝）
RUN apk add --no-cache gdal-tools
WORKDIR /app
ENV NODE_ENV=production
COPY package.json package-lock.json ./
COPY vendor ./vendor
RUN npm ci --omit=dev --no-audit --no-fund
COPY --from=build /app/dist ./dist
USER node
EXPOSE 3001
CMD ["node", "dist/index.js"]

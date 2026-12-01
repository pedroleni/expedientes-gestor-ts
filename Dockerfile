# El contexto de build es la raíz de este repositorio: docker build .
FROM node:22-alpine AS compilacion
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci
COPY tsconfig.json ./
COPY src ./src
RUN npm run build

FROM node:22-alpine AS ejecucion
ENV NODE_ENV=production \
    ESQUEMA_SQL=/app/sql/gestor.sql
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev && npm cache clean --force
COPY --from=compilacion /app/dist ./dist
COPY sql/gestor.sql ./sql/gestor.sql
USER node
EXPOSE 8001
CMD ["node", "dist/servidor.js"]

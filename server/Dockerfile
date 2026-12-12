# 잉크픽 동기화 서버. 컨테이너 하나에 서버와 DB 파일(SQLite)이 같이 있다.
FROM node:22-alpine
ENV NODE_ENV=production
WORKDIR /app
COPY package.json package-lock.json ./
RUN npm ci --omit=dev && npm cache clean --force
COPY src ./src
COPY public ./public
# DB 파일을 두는 곳. 반드시 볼륨에 연결한다(안 하면 컨테이너를 새로 받을 때 노트가 사라진다)
ENV DATA_DIR=/data PORT=8080
RUN mkdir -p /data && chown node:node /data
VOLUME /data
USER node
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8080/api/health || exit 1
CMD ["node", "--disable-warning=ExperimentalWarning", "src/main.js"]

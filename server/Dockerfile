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
# 어느 커밋으로 만든 이미지인지(빌드할 때 넣는다). /api/health 에서 보인다
ARG APP_VERSION=dev
ENV APP_VERSION=$APP_VERSION
RUN apk add --no-cache su-exec && mkdir -p /data && chown node:node /data
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh
VOLUME /data
# root로 시작해서 data 폴더 권한을 맞춘 뒤 node 계정으로 내려간다(entrypoint.sh)
ENTRYPOINT ["/entrypoint.sh"]
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
  CMD wget -qO- http://127.0.0.1:8080/api/health || exit 1
CMD ["node", "--disable-warning=ExperimentalWarning", "src/main.js"]

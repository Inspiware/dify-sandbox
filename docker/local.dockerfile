# Self-contained local build of dify-sandbox for the TeX platform.
#
# Replaces the upstream multi-step generate.sh + templates flow with a single
# multi-stage Dockerfile that builds the Go binaries and assembles the runtime
# image in one `docker build` invocation. No yq, no pre-build script.
#
# Pattern mirrors dify-plugin-daemon/docker/local.dockerfile (tracked in #117).
#
# Defaults target linux/amd64. For arm64, build with:
#   docker build \
#     --build-arg TARGETARCH=arm64 \
#     --build-arg NODEJS_ARCH=linux-arm64 \
#     -f docker/local.dockerfile .

ARG GOLANG_VERSION=1.24.13
ARG PYTHON_BASE=dhi.io/python:3-debian13-sfw-ent-dev
ARG TARGETARCH=amd64
ARG NODEJS_VERSION=v20.20.0
ARG NODEJS_ARCH=linux-x64
ARG NODEJS_MIRROR="https://npmmirror.com/mirrors/node"
ARG DEBIAN_MIRROR="http://deb.debian.org/debian testing main"
ARG PYTHON_PACKAGES="httpx==0.27.2 requests==2.32.3 jinja2==3.1.6 PySocks httpx[socks]"


# ---- Stage 1: build Go binaries (main, env) and the embedded c-shared .so files ----
FROM golang:${GOLANG_VERSION}-bookworm AS builder

ENV DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
       pkg-config \
       libseccomp-dev \
       gcc \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src

COPY go.mod go.sum ./
RUN go mod download

COPY . .

ARG TARGETARCH
RUN CGO_ENABLED=1 GOOS=linux GOARCH=${TARGETARCH} \
        go build -o internal/core/runner/python/python.so \
                 -buildmode=c-shared -ldflags="-s -w" \
                 cmd/lib/python/main.go \
 && CGO_ENABLED=1 GOOS=linux GOARCH=${TARGETARCH} \
        go build -o internal/core/runner/nodejs/nodejs.so \
                 -buildmode=c-shared -ldflags="-s -w" \
                 cmd/lib/nodejs/main.go \
 && GOOS=linux GOARCH=${TARGETARCH} \
        go build -o /out/main -ldflags="-s -w" cmd/server/main.go \
 && GOOS=linux GOARCH=${TARGETARCH} \
        go build -o /out/env  -ldflags="-s -w" cmd/dependencies/init.go


# ---- Stage 2: runtime image (Chainguard hardened Python base, anonymously pullable) ----
FROM ${PYTHON_BASE}

ENV DEBIAN_FRONTEND=noninteractive

ARG DEBIAN_MIRROR
RUN echo "deb ${DEBIAN_MIRROR}" > /etc/apt/sources.list \
    && apt-get update \
    && apt-get install -y --no-install-recommends \
       -o Dpkg::Options::="--force-confdef" \
       -o Dpkg::Options::="--force-confold" \
       pkg-config \
       libseccomp-dev \
       wget \
       curl \
       xz-utils \
       zlib1g \
       expat \
       perl \
       libsqlite3-0 \
       passwd \
    && apt-get clean \
    && rm -rf /var/lib/apt/lists/*

ARG PYTHON_PACKAGES
RUN pip3 install --no-cache-dir ${PYTHON_PACKAGES}

COPY --from=builder /out/main /main
COPY --from=builder /out/env  /env

COPY conf/config.yaml /conf/config.yaml
COPY dependencies/python-requirements.txt /dependencies/python-requirements.txt
COPY docker/entrypoint.sh /entrypoint.sh

RUN chmod +x /main /env /entrypoint.sh

ARG NODEJS_VERSION
ARG NODEJS_ARCH
ARG NODEJS_MIRROR
RUN wget -O "/opt/node-${NODEJS_VERSION}-${NODEJS_ARCH}.tar.xz" \
        "${NODEJS_MIRROR}/${NODEJS_VERSION}/node-${NODEJS_VERSION}-${NODEJS_ARCH}.tar.xz" \
 && export NODE_TAR_XZ="/opt/node-${NODEJS_VERSION}-${NODEJS_ARCH}.tar.xz" \
 && export NODE_DIR="/opt/node-${NODEJS_VERSION}-${NODEJS_ARCH}" \
 && /env \
 && rm -f /env

ENV NODE_TAR_XZ=/opt/node-${NODEJS_VERSION}-${NODEJS_ARCH}.tar.xz
ENV NODE_DIR=/opt/node-${NODEJS_VERSION}-${NODEJS_ARCH}

ENTRYPOINT ["/entrypoint.sh"]

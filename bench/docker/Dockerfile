ARG ZIG_VER=0.17.1

FROM alpine:3.22 AS build
ARG ZIG_VER
RUN apk add --no-cache curl xz git \
    && curl -fsSL "https://ziglang.org/download/${ZIG_VER}/zig-$(uname -m)-linux-${ZIG_VER}.tar.xz" \
        | tar -xJ -C /opt \
    && ln -s /opt/zig-$(uname -m)-linux-${ZIG_VER}/zig /usr/local/bin/zig

WORKDIR /build
COPY bench/runner .
RUN zig build -Doptimize=ReleaseFast -Dcpu=baseline -Dtarget=$(uname -m)-linux-musl

FROM alpine:3.22
RUN apk add --no-cache docker-cli docker-cli-buildx perf
COPY --from=build /build/zig-out/bin/bencher /bin/bencher
ENTRYPOINT ["/bin/bencher"]

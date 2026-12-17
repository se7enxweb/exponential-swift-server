# SPDX-License-Identifier: GPL-2.0-or-later
# exponential-swift-server: build with the Swift 6 toolchain, run on a slim Ubuntu with only the runtime libraries.

# ---- build ----
FROM swift:6.0-noble AS build
RUN export DEBIAN_FRONTEND=noninteractive \
    && apt-get -q update && apt-get -q -y upgrade \
    && apt-get -q install -y libjemalloc-dev \
    && rm -rf /var/lib/apt/lists/*
WORKDIR /build
COPY ./Package.* ./
RUN swift package resolve
COPY . .
RUN swift build -c release --product ExponentialSwiftServer --static-swift-stdlib -Xlinker -ljemalloc
WORKDIR /staging
RUN cp "$(swift build --package-path /build -c release --show-bin-path)/ExponentialSwiftServer" ./ \
    && cp /usr/libexec/swift/linux/swift-backtrace-static ./ \
    && find -L "$(swift build --package-path /build -c release --show-bin-path)/" -regex '.*\.resources$' -exec cp -Ra {} ./ \; \
    && cp -R /build/Public ./Public && cp -R /build/Resources ./Resources \
    && chmod -R a-w ./Public ./Resources

# ---- run ----
FROM ubuntu:noble
RUN export DEBIAN_FRONTEND=noninteractive \
    && apt-get -q update && apt-get -q -y upgrade \
    && apt-get -q install -y libjemalloc2 ca-certificates tzdata libcurl4t64 libxml2 \
    && rm -rf /var/lib/apt/lists/* \
    && useradd --user-group --create-home --system --skel /dev/null --home-dir /app vapor
WORKDIR /app
COPY --from=build --chown=vapor:vapor /staging /app
ENV SWIFT_BACKTRACE=enable=yes,sanitize=yes,threads=all,images=all,interactive=no,swift-backtrace=./swift-backtrace-static
USER vapor:vapor
EXPOSE 8080
ENTRYPOINT ["./ExponentialSwiftServer"]
CMD ["serve", "--env", "production", "--hostname", "0.0.0.0", "--port", "8080"]

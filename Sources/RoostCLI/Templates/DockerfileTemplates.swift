import Foundation

enum DockerfileTemplates {

    // MARK: - Dockerfile

    /// The release payload: the binary, its resource bundles, where a migration registry finds
    /// bundled SQL, `Public/`, and `Sources/Migrations/` for an app without a registry.
    static func dockerfile(appName: String) -> String {
        return """
        # syntax=docker/dockerfile:1
        # Build stage
        FROM swift:6.3.3-noble AS build
        RUN apt-get update && apt-get install -y --no-install-recommends zlib1g-dev && \\
            rm -rf /var/lib/apt/lists/*
        WORKDIR /app
        COPY Package.* ./
        RUN --mount=type=cache,id=\(appName)-swift63,target=/app/.build,sharing=locked swift package resolve
        COPY . .
        RUN --mount=type=cache,id=\(appName)-swift63,target=/app/.build,sharing=locked swift build -c release --product \(appName) && \\
            bin="$(swift build -c release --show-bin-path)" && \\
            mkdir -p /release/Public /release/Sources/Migrations && \\
            cp "$bin/\(appName)" /release/app && \\
            find "$bin" -maxdepth 1 -name '*.resources' -exec cp -a {} /release/ \\; && \\
            cp -a Public/. /release/Public/ && \\
            if [ -d Sources/Migrations ]; then cp -a Sources/Migrations/. /release/Sources/Migrations/; fi

        # Runtime stage
        FROM swift:6.3.3-noble-slim
        RUN apt-get update && apt-get install -y --no-install-recommends zlib1g && \\
            rm -rf /var/lib/apt/lists/*
        WORKDIR /app
        COPY --from=build /release/ /app/
        EXPOSE 8080
        ENV ROOST_HOST=0.0.0.0
        ENV ROOST_PORT=8080
        ENV ROOST_ENV=prod
        ENTRYPOINT ["/app/app"]
        """
    }

    // MARK: - .dockerignore

    static func dockerignore() -> String {
        return """
        .build/
        .swiftpm/
        .git/
        .env
        .env.*
        *.xcodeproj
        DerivedData/
        """
    }
}

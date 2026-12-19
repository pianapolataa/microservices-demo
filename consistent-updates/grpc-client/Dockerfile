# Build context: the repo's protos/ directory.
FROM fullstorydev/grpcurl:v1.9.3 AS grpcurl
FROM alpine:3.22
COPY --from=grpcurl /bin/grpcurl /usr/local/bin/grpcurl
COPY demo.proto /protos/demo.proto
CMD ["sleep", "infinity"]

FROM golang:1.26-alpine AS builder
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY main.go server.go ./
RUN CGO_ENABLED=0 go build -mod=readonly -trimpath -o /bridgey-relay . && mkdir -p /data && chown 10001:10001 /data

FROM scratch
COPY --from=builder /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=builder --chown=10001:10001 /data /data
COPY --from=builder /bridgey-relay /
USER 10001:10001
EXPOSE 8443
ENTRYPOINT ["/bridgey-relay"]

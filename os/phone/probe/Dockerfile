# Probe for task (a): does BuildKit resolve `FROM <stage>${BASE_VARIANT}` to a
# named context when the Dockerfile doesn't define that stage? This mirrors
# upstream's `FROM umbrelos-base${BASE_VARIANT} AS umbrelos`.
ARG BASE_VARIANT=""

FROM busybox:1.37 AS probe-base
RUN echo generic > /variant

FROM probe-base${BASE_VARIANT} AS final
RUN echo "variant: $(cat /variant)" && test "$(cat /variant)" = phone

FROM docker.io/nginx:alpine-slim
LABEL slim nginx
EXPOSE 8080
# USER root
COPY entrypoint.sh /
COPY config.template.json /config.template.json
COPY config.template.iran-access.json /config.template.iran-access.json
COPY xray.template.json /xray.template.json
COPY xray.template.iran-access.json /xray.template.iran-access.json
COPY nginx.template.conf /
RUN mkdir -p /usr/share/nginx/html && \
    apk update && \
    apk add curl wget bash unzip --no-cache && \
    chmod a+x ./entrypoint.sh
COPY index.html /usr/share/nginx/html/

# ENTRYPOINT ["/bin/sh", "-c" , "nginx && ./$XPID run -c config.json && cat log"]
# ENTRYPOINT ["/bin/sh", "-c" , "ping 8.8.8.8"]
ENTRYPOINT [ "./entrypoint.sh" ]

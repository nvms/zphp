# the sandbox php-src's tests run in (tests/phpt/sandbox): the libraries a
# local zphp build links, a php to drive run-tests.php, and the tools tests
# shell out to. tests send signals, kill processes and open sockets; inside
# the container they reach only the run itself
FROM ubuntu:26.04
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
        php-cli python3 git ca-certificates procps locales tzdata tzdata-legacy netbase file \
        libpcre2-dev libsqlite3-dev zlib1g-dev libmysqlclient-dev libpq-dev libssl-dev \
        libnghttp2-dev libcurl4-openssl-dev libxml2-dev libicu-dev libgmp-dev libgd-dev \
        libsodium-dev libldap2-dev libjitterentropy3-dev libzstd-dev \
    && sed -i 's/^# *\(en_US.UTF-8\)/\1/; s/^# *\(de_DE.UTF-8\)/\1/; s/^# *\(fr_FR.UTF-8\)/\1/' /etc/locale.gen && locale-gen \
    && rm -rf /var/lib/apt/lists/*

FROM postgres:17

ENV ORACLE_HOME=/opt/oracle/instantclient
ENV LD_LIBRARY_PATH=/opt/oracle/instantclient
ENV PATH=/opt/oracle/instantclient:$PATH
ENV NLS_LANG=AMERICAN_AMERICA.AL32UTF8

RUN apt-get update \
 && apt-get install -y --no-install-recommends \
        ora2pg libdbi-perl libdbd-pg-perl build-essential libaio1t64 unzip curl ca-certificates \
 && ln -sf /usr/lib/x86_64-linux-gnu/libaio.so.1t64 /usr/lib/x86_64-linux-gnu/libaio.so.1 \
 && mkdir -p /opt/oracle && cd /opt/oracle \
 && curl -fsSLO https://download.oracle.com/otn_software/linux/instantclient/instantclient-basic-linuxx64.zip \
 && curl -fsSLO https://download.oracle.com/otn_software/linux/instantclient/instantclient-sdk-linuxx64.zip \
 && curl -fsSLO https://download.oracle.com/otn_software/linux/instantclient/instantclient-sqlplus-linuxx64.zip \
 && unzip -q -o instantclient-basic-linuxx64.zip \
 && unzip -q -o instantclient-sdk-linuxx64.zip \
 && unzip -q -o instantclient-sqlplus-linuxx64.zip \
 && rm -f *.zip \
 && ln -sfn /opt/oracle/instantclient_* /opt/oracle/instantclient \
 && PERL_MM_USE_DEFAULT=1 cpan -T DBD::Oracle \
 && apt-get purge -y build-essential && apt-get autoremove -y \
 && rm -rf /var/lib/apt/lists/* /root/.cpan/build /root/.cpan/sources

RUN cp /etc/ora2pg/ora2pg.conf /etc/ora2pg/ora2pg.conf.dist

WORKDIR /work

ARG PYTHON_VERSION=3.12
ARG BASE_OS=bookworm
ARG DIALS_VER=3-31-0

FROM docker.io/library/python:$PYTHON_VERSION-slim-$BASE_OS as build
#FROM docker.io/library/ubuntu:jammy
ARG BASE_OS
ARG DIALS_VER
ENV DIALS_VER=${DIALS_VER} DIALS_DIR=/usr/local/dials-v${DIALS_VER}

ENV DEBIAN_FRONTEND=noninteractive
#build-essential \
RUN apt update && apt install -y git xz-utils default-libmysqlclient-dev pkg-config mpich libmpich-dev \
    && rm -rf /var/lib/apt/lists/*

COPY dials-v${DIALS_VER}-linux-x86_64.tar.xz /tmp
RUN tar xJf /tmp/dials-v${DIALS_VER}-linux-x86_64.tar.xz && rm /tmp/dials-v${DIALS_VER}-linux-x86_64.tar.xz
RUN cd dials-installer && python bin/install.py
COPY with_dials.sh /
RUN chmod +x /with_dials.sh

# mpi4py is built from source against the image's MPI (mpicc -shared) so the MPI
# ABI is explicit; a pip wheel expects libmpi.so.12 and fails to import here.
RUN PATH=$DIALS_DIR/conda_base/bin:$PATH pip install mysqlclient \
 && PATH=$DIALS_DIR/conda_base/bin:$PATH MPICC="mpicc -shared" pip install --no-cache-dir --no-binary=mpi4py mpi4py

#RUN MYSQLCLIENT_CFLAGS="-I/usr/include/mariadb -I/usr/include/mariadb/mysql" \
#    MYSQLCLIENT_LDFLAGS="-L/usr/lib/x86_64-linux-gnu/ -lmariadb" \
#    PATH=/usr/local/dials-v${DIALS_VER}/conda_base/bin:$PATH pip install mysqlclient

# TODO: install sshd so that localhost can connect and X11-forward.
#RUN apt update && apt install -y sshd \
#    && rm -rf /var/lib/apt/lists/*

#MYSQLCLIENT_CFLAGS and MYSQLCLIENT_LDFLAGS
# source /usr/local/dials-v${DIALS_VER}/dials_env.sh && ls /usr/local/dials-v${DIALS_VER}/build/bin
#WORKDIR /app
#CMD ["certified", "serve", "authorizer:main.app", "https://0.0.0.0:3443"]
ENTRYPOINT [ "/with_dials.sh" ]

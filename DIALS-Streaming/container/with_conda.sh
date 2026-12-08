#!/bin/bash

# this script inlines the environment setup
# done inside CONDA_PREFIX and cctbx.python.
# Thus, both the conda and python commands point
# to appropriate defaults.

source $DIALS_DIR/dials_env.sh
PYVER=$(cd $DIALS_DIR/conda_base/lib && ls -d python3.* | head -1 | sed s/python//)
cd data
export CONDA_PREFIX=$DIALS_DIR/conda_base
export PATH="$CONDA_PREFIX/bin:$PATH"
for f in $CONDA_PREFIX/etc/conda/activate.d/*.sh; do
  source $f
done

unset PYTHONHOME
LC_ALL=en_US.UTF-8
export LC_ALL
LIBTBX_BUILD="$DIALS_DIR/build"
export LIBTBX_BUILD
LIBTBX_PYEXE_BASENAME="python"
export LIBTBX_PYEXE_BASENAME
LIBTBX_DISPATCHER_NAME="libtbx.python"
export LIBTBX_DISPATCHER_NAME

# work around broken library environments by setting absolute PYTHONPATH
# and LD_LIBRARY_PATH
SSL_CERT_FILE="$LIBTBX_BUILD/../conda_base/lib/python$PYVER/site-packages/certifi/cacert.pem"
export SSL_CERT_FILE
OPENBLAS_NUM_THREADS="1"
export OPENBLAS_NUM_THREADS
PYTHONPATH="$LIBTBX_BUILD/xia2/lib/python$PYVER/site-packages:$LIBTBX_BUILD/dials/lib/python$PYVER/site-packages:$LIBTBX_BUILD/dxtbx/lib/python$PYVER/site-packages:$LIBTBX_BUILD/../modules/cctbx_project:$LIBTBX_BUILD/../modules/xia2/src:$LIBTBX_BUILD/../modules/dials/src:$LIBTBX_BUILD/../modules:$LIBTBX_BUILD/../modules/dxtbx/src:$LIBTBX_BUILD/../modules/cctbx_project/boost_adaptbx:$LIBTBX_BUILD/lib:$LIBTBX_BUILD/../conda_base/lib/python$PYVER/site-packages"
LD_LIBRARY_PATH="$LIBTBX_BUILD/lib:$LIBTBX_BUILD/../conda_base/lib"
export LD_LIBRARY_PATH

PATH="$LIBTBX_BUILD/bin:$PATH"
export PATH
# ------------------------------------------------------------------------
# included from $DIALS_DIR/build/dispatcher_include_dials.sh
export DIALS="$DIALS_DIR"
export DIALS_VERSION=v$DIALS_VER
export DIALS_ENVIRONMENT=1
export DIALS_MTYPE=intel-linux-2.6-x86_64

if [ "$PHENIX_GUI_ENVIRONMENT" = "1" ]; then
  if [ -z "$DISABLE_PHENIX_GUI" ]; then
    export BOOST_ADAPTBX_FPE_DEFAULT=1
    export BOOST_ADAPTBX_SIGNALS_DEFAULT=1
  fi
fi

if [ ! -z "$QB_PYTHONPATH" ]; then
  export PYTHONPATH=$PYTHONPATH:$QB_PYTHONPATH
fi
if [ ! -z "$QB_LD_LIBRARY_PATH" ]; then
  export LD_LIBRARY_PATH=$LD_LIBRARY_PATH:$QB_LD_LIBRARY_PATH
fi
if [ ! -z "$QB_DYLD_LIBRARY_PATH" ]; then
  export DYLD_LIBRARY_PATH=$DYLD_LIBRARY_PATH:$QB_DYLD_LIBRARY_PATH
fi

/bin/sh -c "$@"

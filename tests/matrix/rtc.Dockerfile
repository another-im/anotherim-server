# The MatrixRTC block's Matrix + LiveKit participant (tests/matrix/rtc.sh,
# tests/matrix/mxrtc.py, compose.matrixrtc.yaml's mxrtc service): the rig
# client's Python and matrix-nio with its end-to-end encryption (Olm for the
# call keys' to-device messages), plus LiveKit's Python SDK (livekit, its
# native FFI over LiveKit's libwebrtc: a headless participant that publishes
# a tone and a test pattern and decrypts what it subscribes, with the frame
# E2EE of Element Call's per-participant key mode) and websockets (the raw
# signalling capture of the protobuf vectors). The driver is mounted, not
# copied, so a change to it needs no rebuild.
ARG PYTHON_IMAGE=docker.io/library/python@sha256:d98cc29d3266e535dd9da1099688d9cb3ca4753813571e071763d17725460962
FROM ${PYTHON_IMAGE}
RUN pip install --no-cache-dir --root-user-action=ignore 'matrix-nio[e2e]==0.26.0' 'livekit==1.2.1' 'websockets==15.0.1' \
 && python3 -c 'import nio, nio.crypto, livekit.rtc, websockets; print("livekit", livekit.rtc.__version__)'
ENV PYTHONUNBUFFERED=1

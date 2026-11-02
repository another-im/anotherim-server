# The federation rig's client (tests/matrix.sh, compose.matrix.yaml): Python
# with matrix-nio, end-to-end encryption included (vodozemac's bindings,
# for the encrypted suites), driving the Matrix side through Synapse's
# client API (mx.py), and the standard library's XML for the XMPP side
# (xmpp.py over tests/xmpp-client.py's stream and SASL2). The drivers
# themselves are mounted, not copied, so a change to them needs no rebuild.
ARG PYTHON_IMAGE=docker.io/library/python@sha256:d98cc29d3266e535dd9da1099688d9cb3ca4753813571e071763d17725460962
FROM ${PYTHON_IMAGE}
RUN pip install --no-cache-dir --root-user-action=ignore 'matrix-nio[e2e]==0.26.0' \
 && python3 -c 'import nio, nio.crypto; print("matrix-nio", nio.__version__ if hasattr(nio, "__version__") else "ok")'
ENV PYTHONUNBUFFERED=1

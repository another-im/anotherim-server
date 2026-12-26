# The telephone company of tests/sip.sh: Asterisk, a SIP server of other
# people's making, with python3 to look at the sound it recorded.
FROM docker.io/library/alpine:3.23
RUN apk add --no-cache asterisk asterisk-srtp asterisk-sounds-en python3 openssl && asterisk -V && rm -rf /etc/asterisk && mkdir /etc/asterisk
COPY *.conf /etc/asterisk/
COPY tone.py /
EXPOSE 5060/udp 5061
CMD ["asterisk", "-f", "-vvv"]

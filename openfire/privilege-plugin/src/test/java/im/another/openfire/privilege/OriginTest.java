/*
 * Copyright (C) 2026 Paavel A.
 * SPDX-License-Identifier: MIT
 */
package im.another.openfire.privilege;

import io.netty.channel.ChannelHandlerContext;
import io.netty.channel.ChannelInboundHandlerAdapter;
import io.netty.channel.embedded.EmbeddedChannel;
import io.netty.util.concurrent.DefaultEventExecutorGroup;
import org.jivesoftware.openfire.Connection;
import org.jivesoftware.openfire.nio.NettyConnection;
import org.jivesoftware.openfire.nio.NettyConnectionHandler;
import org.junit.jupiter.api.Test;

import java.util.concurrent.BlockingQueue;
import java.util.concurrent.LinkedBlockingQueue;
import java.util.concurrent.TimeUnit;

import static org.junit.jupiter.api.Assertions.assertEquals;
import static org.junit.jupiter.api.Assertions.assertNull;
import static org.junit.jupiter.api.Assertions.assertSame;
import static org.junit.jupiter.api.Assertions.assertThrows;

class OriginTest {

    private record Seen(Object message, Connection connection, Connection without, Thread thread) { }

    @Test
    void eachConnectionsStanzasAreItsOwn() throws Exception {
        final DefaultEventExecutorGroup group = new DefaultEventExecutorGroup(4);
        try {
            final BlockingQueue<Seen> seen = new LinkedBlockingQueue<>();
            final EmbeddedChannel[] channels = new EmbeddedChannel[8];
            final NettyConnection[] connections = new NettyConnection[8];
            for (int i = 0; i < channels.length; i++) {
                final EmbeddedChannel channel = channels[i] = new EmbeddedChannel();
                channel.pipeline().addLast(group, "openfire", new ChannelInboundHandlerAdapter() {
                    @Override
                    public void channelRead(final ChannelHandlerContext context, final Object message) {
                        seen.add(new Seen(message, Origin.current(), Origin.without(Origin::current), Thread.currentThread()));
                    }
                });
                connections[i] = new NettyConnection(channel.pipeline().firstContext(), null, null);
                channel.attr(NettyConnectionHandler.CONNECTION).set(connections[i]);
                Origin.place(channel.pipeline(), group, "openfire");
                Origin.place(channel.pipeline(), group, "openfire");
            }
            for (int n = 0; n < 400; n++) {
                channels[n % 8].writeInbound(n);
            }
            for (int n = 0; n < 400; n++) {
                final Seen one = seen.poll(10, TimeUnit.SECONDS);
                assertSame(connections[(Integer) one.message() % 8], one.connection());
                assertNull(one.without());
            }
            // off again: no origin
            new Origin().removeHandlerFrom(channels[0].pipeline());
            channels[0].writeInbound(1000);
            assertNull(seen.poll(10, TimeUnit.SECONDS).connection());
        } finally {
            group.shutdownGracefully(0, 1, TimeUnit.SECONDS);
        }
    }

    @Test
    void whereOpenfiresHandlerIsMissingThereIsNone() {
        final EmbeddedChannel channel = new EmbeddedChannel();
        assertThrows(IllegalStateException.class, () -> new Origin().addNewHandlerTo(channel.pipeline(), new DefaultEventExecutorGroup(1)));
        assertEquals(null, channel.pipeline().context(Origin.NAME));
        assertNull(Origin.current());
    }
}

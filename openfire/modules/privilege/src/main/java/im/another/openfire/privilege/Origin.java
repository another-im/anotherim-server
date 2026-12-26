/*
 * Copyright (C) 2026 Another Foundation MTÜ
 *
 * Licensed under the GNU General Public License, version 3 (the "License");
 * you may not use this file except in compliance with the License.
 * You may obtain a copy of the License at
 *
 *     https://www.gnu.org/licenses/gpl-3.0.txt
 *
 * Unless required by applicable law or agreed to in writing, software
 * distributed under the License is distributed on an "AS IS" BASIS,
 * WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
 * See the License for the specific language governing permissions and
 * limitations under the License.
 */
package im.another.openfire.privilege;

import io.netty.channel.ChannelHandlerContext;
import io.netty.channel.ChannelInboundHandlerAdapter;
import io.netty.channel.ChannelPipeline;
import io.netty.util.concurrent.EventExecutorGroup;
import org.jivesoftware.openfire.Connection;
import org.jivesoftware.openfire.nio.NettyChannelHandlerFactory;
import org.jivesoftware.openfire.nio.NettyConnectionHandler;

import java.util.function.Supplier;

/**
 * Knows the connection a stanza came in on. Openfire shows an interceptor no session for a component's stanza, only the
 * stanza, and what it says of its sender proves nothing. So a handler stands before Openfire's own on every connection to
 * the component ports and notes the connection for as long as Openfire works on what it brought, which it does on the
 * same thread. Where the handler cannot be placed no stanza has an origin, and every privilege is refused.
 */
final class Origin implements NettyChannelHandlerFactory {

    static final String NAME = "privilegeOrigin";
    private static final ThreadLocal<Connection> CURRENT = new ThreadLocal<>();

    /** The connection whose data this thread works on, null for none of a component port's. */
    static Connection current() {
        return CURRENT.get();
    }

    /** Does something that is the server's own work, not the connection's. */
    static <T> T without(final Supplier<T> work) {
        final Connection saved = CURRENT.get();
        CURRENT.remove();
        try {
            return work.get();
        } finally {
            if (saved != null) {
                CURRENT.set(saved);
            }
        }
    }

    @Override
    public void addNewHandlerTo(final ChannelPipeline pipeline, final EventExecutorGroup executor) {
        final ChannelHandlerContext openfires = pipeline.context(NettyConnectionHandler.class);
        if (openfires == null) {
            throw new IllegalStateException("no handler of Openfire's in the pipeline");
        }
        place(pipeline, executor, openfires.name());
    }

    /** Places the handler before another, on the thread that runs that one. */
    static void place(final ChannelPipeline pipeline, final EventExecutorGroup executor, final String before) {
        if (pipeline.context(NAME) == null) {
            pipeline.addBefore(executor, before, NAME, new Marker());
        }
    }

    @Override
    @Deprecated
    public void addNewHandlerTo(final ChannelPipeline pipeline) {
        throw new UnsupportedOperationException("needs the executor of Openfire's handler");
    }

    @Override
    public void removeHandlerFrom(final ChannelPipeline pipeline) {
        if (pipeline.context(NAME) != null) {
            pipeline.remove(NAME);
        }
    }

    private static final class Marker extends ChannelInboundHandlerAdapter {
        @Override
        public void channelRead(final ChannelHandlerContext context, final Object message) {
            final Connection connection = context.channel().attr(NettyConnectionHandler.CONNECTION).get();
            if (connection != null) {
                CURRENT.set(connection);
            }
            try {
                context.fireChannelRead(message);
            } finally {
                CURRENT.remove();
            }
        }
    }
}

package im.another.openfire.server;
/** One part of the plugin: started after Openfire's own modules, stopped in reverse order. */
public interface Module { String name(); void start() throws Exception; void stop(); }

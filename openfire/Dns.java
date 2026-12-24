// make check's DNS query in the Openfire image (openfire/dns.sh), run from
// source by the image's own Java: `java Dns.java TYPE NAME [NAMESERVER]`.
// It prints the records' data a line each, as dig +short does, and exits 2
// when no server answered. The JDK's own DNS client, nothing else.
import java.util.Hashtable;
import javax.naming.NameNotFoundException;
import javax.naming.NamingEnumeration;
import javax.naming.NamingException;
import javax.naming.directory.Attribute;
import javax.naming.directory.InitialDirContext;

public class Dns {
    public static void main(String[] args) {
        String type = args[0], name = args[1];
        Hashtable<String, String> env = new Hashtable<>();
        env.put("java.naming.factory.initial", "com.sun.jndi.dns.DnsContextFactory");
        env.put("java.naming.provider.url", args.length > 2 ? "dns://" + args[2] : "dns:");
        env.put("com.sun.jndi.dns.timeout.initial", "3000");
        env.put("com.sun.jndi.dns.timeout.retries", "2");
        // the zone's own name server does not recurse, and need not
        if (args.length > 2) env.put("com.sun.jndi.dns.recursion", "false");
        try {
            Attribute a = new InitialDirContext(env).getAttributes(name, new String[] { type }).get(type);
            if (a == null) return;
            for (NamingEnumeration<?> e = a.getAll(); e.hasMore();) {
                String v = e.next().toString();
                // SOA: the primary name server alone; TXT: in quotes, as dig prints it
                if (type.equals("SOA")) v = v.split(" ")[0];
                if (type.equals("TXT") && !v.startsWith("\"")) v = "\"" + v + "\"";
                System.out.println(v);
            }
        } catch (NameNotFoundException e) {
            // no such name: no records
        } catch (NamingException e) {
            System.exit(2);
        }
    }
}

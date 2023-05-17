interface Isomething {
    public static void example(String[] args) {}
}

final class HelloWorldApp implements Isomething {
    public String smth = "sjopafjpqjpowfjop";

    public static void main(String[] args) {
	int i = 0;
        float f = 3.0f;
	double d = 3.14d;
	long l = 10L;
        String output = "Hello World!";
	System.out.println(i + f);
        System.out.println(output); // Display the string.
        i += 100000;
        f *= 2;
	l *= 100000;
        System.out.println(i + f + l);
    }
}

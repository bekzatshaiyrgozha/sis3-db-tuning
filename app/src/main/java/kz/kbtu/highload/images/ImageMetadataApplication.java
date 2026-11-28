package kz.kbtu.highload.images;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.boot.context.properties.ConfigurationPropertiesScan;

@SpringBootApplication
@ConfigurationPropertiesScan
public class ImageMetadataApplication {
    public static void main(String[] args) {
        SpringApplication.run(ImageMetadataApplication.class, args);
    }
}

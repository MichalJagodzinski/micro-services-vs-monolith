package com.thesis.monolith.common;

import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RestController;

import java.util.Map;

@RestController
public class HealthController {

    @GetMapping("/")
    public Map<String, String> root() {
        return Map.of(
            "service", "monolith",
            "status", "UP",
            "version", "1.0.0"
        );
    }
}

package com.thesis.orderservice;

import jakarta.validation.constraints.*;
import lombok.*;
import org.springframework.boot.web.client.RestTemplateBuilder;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.*;
import org.springframework.web.client.RestTemplate;

import java.math.BigDecimal;
import java.time.Duration;
import java.time.Instant;
import java.util.UUID;

@RestController
@RequestMapping("/api/orders")
@RequiredArgsConstructor
class OrderController {

    private final OrderService orderService;

    @PostMapping
    public ResponseEntity<OrderResponse> create(@RequestBody @jakarta.validation.Valid CreateOrderRequest req) {
        Order o = orderService.createOrder(req.customerId(), req.productId(), req.quantity(), req.unitPrice());
        return ResponseEntity.status(HttpStatus.CREATED).body(OrderResponse.from(o));
    }

    @GetMapping("/{id}")
    public ResponseEntity<OrderResponse> get(@PathVariable UUID id) {
        return ResponseEntity.ok(OrderResponse.from(orderService.getOrder(id)));
    }
}

record CreateOrderRequest(
    @NotBlank String customerId,
    @NotBlank String productId,
    @Min(1) Integer quantity,
    @DecimalMin("0.01") BigDecimal unitPrice
) {}

record OrderResponse(UUID id, String customerId, String productId, Integer quantity,
                     BigDecimal totalAmount, String status, Instant createdAt) {
    static OrderResponse from(Order o) {
        return new OrderResponse(o.getId(), o.getCustomerId(), o.getProductId(),
            o.getQuantity(), o.getTotalAmount(), o.getStatus(), o.getCreatedAt());
    }
}

@Configuration
class WebConfig {
    @Bean
    public RestTemplate restTemplate(RestTemplateBuilder builder) {
        return builder
            .setConnectTimeout(Duration.ofSeconds(2))
            .setReadTimeout(Duration.ofSeconds(5))
            .build();
    }
}

@RestController
class HealthController {
    @GetMapping("/")
    public java.util.Map<String, String> root() {
        return java.util.Map.of("service", "order-service", "status", "UP");
    }
}

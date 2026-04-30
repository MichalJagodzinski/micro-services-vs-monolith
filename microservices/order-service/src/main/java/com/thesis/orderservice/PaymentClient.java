package com.thesis.orderservice;

import io.github.resilience4j.circuitbreaker.annotation.CircuitBreaker;
import io.github.resilience4j.retry.annotation.Retry;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpEntity;
import org.springframework.http.HttpHeaders;
import org.springframework.http.MediaType;
import org.springframework.stereotype.Component;
import org.springframework.web.client.RestClientException;
import org.springframework.web.client.RestTemplate;

import java.math.BigDecimal;
import java.util.Map;
import java.util.UUID;

@Component
@RequiredArgsConstructor
@Slf4j
public class PaymentClient {

    private final RestTemplate restTemplate;

    @Value("${app.services.payment-url:http://payment-service:8082}")
    private String paymentUrl;

    @CircuitBreaker(name = "payment", fallbackMethod = "fallback")
    @Retry(name = "payment")
    public boolean authorize(UUID orderId, String customerId, BigDecimal amount) {
        HttpHeaders headers = new HttpHeaders();
        headers.setContentType(MediaType.APPLICATION_JSON);

        Map<String, Object> body = Map.of(
            "orderId", orderId.toString(),
            "customerId", customerId,
            "amount", amount
        );

        @SuppressWarnings("rawtypes")
        Map response = restTemplate.postForObject(
            paymentUrl + "/api/payments",
            new HttpEntity<>(body, headers),
            Map.class);

        if (response == null) return false;
        return Boolean.TRUE.equals(response.get("approved"));
    }

    @SuppressWarnings("unused")
    boolean fallback(UUID orderId, String customerId, BigDecimal amount, Throwable t) {
        log.warn("Payment circuit breaker fallback for order={}: {}", orderId, t.toString());
        return false;
    }
}
